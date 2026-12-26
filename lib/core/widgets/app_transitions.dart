import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../ui/app_design_tokens.dart';
import '../ui/ui_interaction_coordinator.dart';
import 'app_edge_fade_mask.dart';
import 'app_interaction_feedback.dart';
import 'interaction_effects.dart';

export 'interaction_effects.dart' show kAppMotionFast, kAppPlaybackIconDuration;

const kAppFadeDuration = Duration(milliseconds: 320);
const kAppFadeCurve = Curves.easeInOutCubic;
const kPlaceholderContentTransitionDuration = Duration(milliseconds: 220);
const kAppMotionStandard = AppDesignTokens.defaultMotionStandard;
const kAppMotionSlow = AppDesignTokens.defaultMotionSlow;
const kAppSelectionDuration = Duration(milliseconds: 120);
const kAppPagePushDuration = Duration(milliseconds: 320);
const kAppPagePopDuration = Duration(milliseconds: 260);
const kAppOverlayDuration = Duration(milliseconds: 260);

/// Fast-attack spring deceleration curve without overshoot for menus and overlays.
const Curve kAppSpringCurve = Cubic(0.18, 0.9, 0.25, 1.0);

/// Emphasized fast-out curve for crisp page and panel deceleration.
const Curve kAppFastOutCurve = Cubic(0.2, 0.0, 0.0, 1.0);

/// Subtle spring release curve with slight overshoot for tactile micro-interactions.
const Curve kAppSpringBackCurve = Curves.easeOutBack;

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
  late bool _visible;
  late bool _retained;
  AnimationController? _controller;
  Animation<double>? _opacity;
  CurvedAnimation? _scaleCurveAnimation;
  Animation<double>? _scale;
  bool _delayComplete = true;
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
    if (status == AnimationStatus.dismissed && !_visible && _retained) {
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
    final opacity =
        _opacity ??
        (_visible ? kAlwaysCompleteAnimation : kAlwaysDismissedAnimation);
    final scale = _scale ?? kAlwaysCompleteAnimation;
    final animated = AppFadeTransition(
      opacity: opacity,
      child: widget.beginScale == 1
          ? widget.child
          : AppInteractionEffects.of(context).buildScaleTransition(
              scale: scale,
              child: widget.child,
            ),
    );
    return IgnorePointer(
      ignoring: !widget.visible,
      child: ExcludeFocus(
        excluding: !widget.visible,
        child: ExcludeSemantics(
          excluding: !widget.visible,
          child: RepaintBoundary(child: animated),
        ),
      ),
    );
  }
}

typedef _PageTransitionBuilder = Widget Function(BuildContext, Widget);

class AppNavigationInputLock extends StatefulWidget {
  const AppNavigationInputLock({
    super.key,
    required this.navigationAllowed,
    required this.child,
    this.onLockedKeyEvent,
  });

  final ValueListenable<bool> navigationAllowed;
  final Widget child;
  final ValueChanged<KeyEvent>? onLockedKeyEvent;

  @override
  State<AppNavigationInputLock> createState() => _AppNavigationInputLockState();
}

class _AppNavigationInputLockState extends State<AppNavigationInputLock> {
  final GlobalKey _pointerBarrierKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.navigationAllowed.addListener(_handleChanged);
    FocusManager.instance.addEarlyKeyEventHandler(_handleKeyEvent);
  }

  @override
  void didUpdateWidget(AppNavigationInputLock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.navigationAllowed != widget.navigationAllowed) {
      oldWidget.navigationAllowed.removeListener(_handleChanged);
      widget.navigationAllowed.addListener(_handleChanged);
      _handleChanged();
    }
  }

  void _handleChanged() {
    // Block another pointer event even before the next widget frame is built.
    final barrier = _pointerBarrierKey.currentContext?.findRenderObject();
    if (barrier is RenderAbsorbPointer) {
      barrier.absorbing = !widget.navigationAllowed.value;
    }
  }

  KeyEventResult _handleKeyEvent(KeyEvent event) {
    if (widget.navigationAllowed.value) return KeyEventResult.ignored;
    widget.onLockedKeyEvent?.call(event);
    return KeyEventResult.handled;
  }

  @override
  void deactivate() {
    widget.navigationAllowed.removeListener(_handleChanged);
    FocusManager.instance.removeEarlyKeyEventHandler(_handleKeyEvent);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    widget.navigationAllowed.addListener(_handleChanged);
    FocusManager.instance.addEarlyKeyEventHandler(_handleKeyEvent);
    _handleChanged();
  }

  @override
  void dispose() {
    widget.navigationAllowed.removeListener(_handleChanged);
    FocusManager.instance.removeEarlyKeyEventHandler(_handleKeyEvent);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AbsorbPointer(
      key: _pointerBarrierKey,
      absorbing: !widget.navigationAllowed.value,
      child: widget.child,
    );
  }
}

// Headers keep their layout and inherited state inside the page. Only their
// painting moves above the navigator's sliding page backgrounds.
class AppPageTransitionHost extends SingleChildRenderObjectWidget {
  AppPageTransitionHost({
    super.key,
    required Widget child,
    this.enabled = true,
  }) : super(child: _PageTransitionHostChildBoundary(child: child));

  final bool enabled;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPageTransitionHost(enabled);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderPageTransitionHost).enabled = enabled;
  }
}

// Isolates the navigator / tab-stack child into its own composited layer so
// header animation ticks on _RenderPageTransitionHost reuse that layer in O(1)
// instead of repainting the entire page subtree on every frame.
class _PageTransitionHostChildBoundary extends SingleChildRenderObjectWidget {
  const _PageTransitionHostChildBoundary({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPageTransitionHostChildBoundary();
}

class _RenderPageTransitionHostChildBoundary extends RenderProxyBox {
  @override
  bool get isRepaintBoundary => true;
}

class _RenderPageTransitionHost extends RenderProxyBox {
  _RenderPageTransitionHost(this._enabled);

  final Set<_RenderPageHeader> headers = {};
  bool _enabled;
  bool _lifting = false;

  @override
  bool get isRepaintBoundary => true;

  bool get enabled => _enabled;
  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    syncLifting();
  }

  bool get isLifting => _lifting;

  void syncLifting() {
    final next =
        _enabled && headers.any((header) => header.isTransitioning());
    if (_lifting == next) return;
    _lifting = next;
    for (final header in headers) {
      header.markNeedsPaint();
    }
    markNeedsPaint();
  }

  // Paths are stored from leaf (header) to root (this) so single-header frames
  // avoid reversing or copying the list.
  int _comparePaintOrder(
    List<RenderObject> firstPath,
    List<RenderObject> secondPath,
  ) {
    var firstIndex = firstPath.length - 1;
    var secondIndex = secondPath.length - 1;
    while (firstIndex >= 0 &&
        secondIndex >= 0 &&
        firstPath[firstIndex] == secondPath[secondIndex]) {
      firstIndex--;
      secondIndex--;
    }
    if (firstIndex < 0 || secondIndex < 0) {
      return firstPath.length.compareTo(secondPath.length);
    }
    var order = 0;
    firstPath[firstIndex + 1].visitChildren((sibling) {
      if (order != 0) return;
      if (identical(sibling, firstPath[firstIndex])) {
        order = -1;
      } else if (identical(sibling, secondPath[secondIndex])) {
        order = 1;
      }
    });
    return order;
  }

  @override
  void dispose() {
    for (final header in headers) {
      header.clearHostLayers();
    }
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!_lifting) {
      for (final header in headers) {
        header.clearHostLayers();
      }
      return;
    }
    final visibleHeaders =
        <
          ({_RenderPageHeader header, List<RenderObject> path, double opacity})
        >[];
    for (final header in headers) {
      if (!header.attached || !header.hasSize || header.child == null) {
        header.clearHostLayers();
        continue;
      }
      final path = <RenderObject>[header];
      final animations = <Animation<double>>{};
      var visible = true;
      var prepared = false;
      var opacity = 1.0;
      for (
        RenderObject? ancestor = header.parent;
        ancestor != this;
        ancestor = ancestor.parent
      ) {
        if (ancestor == null ||
            ancestor is RenderOffstage && ancestor.offstage ||
            ancestor is RenderOpacity && ancestor.opacity == 0) {
          visible = false;
          break;
        }
        path.add(ancestor);
        if (ancestor is RenderOpacity) opacity *= ancestor.opacity;
        if (ancestor is RenderAnimatedOpacity) {
          animations.add(ancestor.opacity);
          opacity *= ancestor.opacity.value;
          if (ancestor is _RenderPreparedOpacity) prepared = true;
        }
      }
      if (!visible || (opacity == 0 && !prepared)) {
        header.clearHostLayers();
        continue;
      }
      header.updateAncestorAnimations(observed: animations);
      path.add(this);
      visibleHeaders.add((header: header, path: path, opacity: opacity));
    }
    // Cached tabs can reverse their Stack order without mounting new headers.
    // Sort only visible headers and reuse the ancestry collected above for
    // each comparison; hidden cached pages add no sorting or listener work.
    if (visibleHeaders.length > 1) {
      visibleHeaders.sort((a, b) => _comparePaintOrder(a.path, b.path));
    }
    for (final entry in visibleHeaders) {
      final header = entry.header;
      final viewport = header.viewport.currentContext?.findRenderObject();
      if (viewport is! RenderBox || !viewport.hasSize) {
        header.clearHostLayers();
        continue;
      }
      final clip = MatrixUtils.transformRect(
        viewport.getTransformTo(this),
        Offset.zero & viewport.size,
      );
      void paintTransformed(PaintingContext context, Offset offset) {
        header._transformLayer.layer = context.pushTransform(
          needsCompositing,
          offset,
          header.getTransformTo(this),
          (context, offset) => context.paintChild(header.child!, offset),
          oldLayer: header._transformLayer.layer,
        );
      }

      void paintClipped(PaintingContext context, Offset offset) {
        header._clipRectLayer.layer = context.pushClipRect(
          needsCompositing,
          offset,
          clip,
          paintTransformed,
          oldLayer: header._clipRectLayer.layer,
        );
      }

      final alpha = (entry.opacity * 255).round().clamp(0, 255);
      final alignOpacity = defaultTargetPlatform == TargetPlatform.windows;
      if (alpha >= 255 && !alignOpacity) {
        header.clearOpacityLayer();
        paintClipped(context, offset);
      } else {
        header._opacityLayer.layer = context.pushOpacity(
          offset,
          alpha,
          paintClipped,
          oldLayer: header._opacityLayer.layer ??
              (alignOpacity ? _PixelAlignedOpacityLayer() : null),
        );
      }
    }
  }
}

class _PageHeaderPaint extends SingleChildRenderObjectWidget {
  const _PageHeaderPaint({
    required this.host,
    required this.animation,
    required this.viewport,
    required this.isTransitioning,
    required super.child,
  });

  final _RenderPageTransitionHost host;
  final Listenable animation;
  final GlobalKey viewport;
  final bool Function() isTransitioning;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPageHeader(host, animation, viewport, isTransitioning);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPageHeader renderObject,
  ) {
    renderObject.update(host, animation, viewport, isTransitioning);
  }
}

class _RenderPageHeader extends RenderProxyBox {
  _RenderPageHeader(
    this.host,
    this.animation,
    this.viewport,
    this.isTransitioning,
  );

  _RenderPageTransitionHost host;
  Listenable animation;
  GlobalKey viewport;
  bool Function() isTransitioning;
  final Set<Animation<double>> _ancestorAnimations = {};
  final LayerHandle<OpacityLayer> _opacityLayer = LayerHandle<OpacityLayer>();
  final LayerHandle<ClipRectLayer> _clipRectLayer =
      LayerHandle<ClipRectLayer>();
  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();

  void _handleAnimationChanged() {
    host.syncLifting();
    if (host.isLifting) host.markNeedsPaint();
  }

  void _handleAncestorAnimationChanged() {
    if (host.isLifting) host.markNeedsPaint();
  }

  void clearOpacityLayer() {
    _opacityLayer.layer = null;
  }

  void clearHostLayers() {
    _opacityLayer.layer = null;
    _clipRectLayer.layer = null;
    _transformLayer.layer = null;
  }

  void updateAncestorAnimations({Set<Animation<double>>? observed}) {
    final animations = observed ?? <Animation<double>>{};
    if (observed == null) {
      for (
        RenderObject? ancestor = parent;
        ancestor != null && ancestor != host;
        ancestor = ancestor.parent
      ) {
        if (ancestor is RenderAnimatedOpacity) animations.add(ancestor.opacity);
      }
    }
    if (_ancestorAnimations.length == animations.length &&
        _ancestorAnimations.containsAll(animations)) {
      return;
    }
    for (final animation in _ancestorAnimations.difference(animations)) {
      animation.removeListener(_handleAncestorAnimationChanged);
    }
    for (final animation in animations.difference(_ancestorAnimations)) {
      animation.addListener(_handleAncestorAnimationChanged);
    }
    _ancestorAnimations
      ..clear()
      ..addAll(animations);
  }

  void update(
    _RenderPageTransitionHost nextHost,
    Listenable nextAnimation,
    GlobalKey nextViewport,
    bool Function() nextIsTransitioning,
  ) {
    isTransitioning = nextIsTransitioning;
    if (host == nextHost &&
        animation == nextAnimation &&
        viewport == nextViewport) {
      if (attached) {
        updateAncestorAnimations();
        host.syncLifting();
      }
      return;
    }
    if (attached) _unregister();
    host = nextHost;
    animation = nextAnimation;
    viewport = nextViewport;
    if (attached) _register();
    markNeedsPaint();
  }

  void _register() {
    host.headers.add(this);
    animation.addListener(_handleAnimationChanged);
    // Ancestor fades normally update only their own composited opacity layer.
    // Lifted headers paint outside that layer and must repaint on those ticks.
    updateAncestorAnimations();
    host.syncLifting();
    if (host.isLifting) host.markNeedsPaint();
  }

  void _unregister() {
    for (final animation in _ancestorAnimations) {
      animation.removeListener(_handleAncestorAnimationChanged);
    }
    _ancestorAnimations.clear();
    host.headers.remove(this);
    animation.removeListener(_handleAnimationChanged);
    host.syncLifting();
    if (host.isLifting) host.markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _register();
  }

  @override
  void detach() {
    _unregister();
    clearHostLayers();
    super.detach();
  }

  @override
  void dispose() {
    clearHostLayers();
    super.dispose();
  }

  @override
  void markNeedsPaint() {
    super.markNeedsPaint();
    if (attached && host.isLifting) host.markNeedsPaint();
  }

  @override
  void markNeedsLayout() {
    super.markNeedsLayout();
    if (attached && host.isLifting) host.markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // Layout, semantics and hit testing stay in the page; lift only while a
    // route or tab transition is active so overlays such as tooltips paint
    // above settled headers and modal barriers can cover them.
    if (!host.isLifting) super.paint(context, offset);
  }
}

// Animation ownership stays with the route/tab; regions only choose which
// transition to display, without moving header state out of its page.
class _AppPageMotionScope extends InheritedWidget {
  _AppPageMotionScope({
    super.key,
    required this.contentBuilder,
    required this.headerBuilder,
    required this.headerAnimation,
    required this.slidingHeaderOpacity,
    required this.headerViewport,
    required this.isTransitioning,
    this.configuration,
    required super.child,
  });

  final _PageTransitionBuilder contentBuilder;
  final _PageTransitionBuilder headerBuilder;
  final Listenable headerAnimation;
  final Animation<double> slidingHeaderOpacity;
  late final glassProgress = _headerGlassProgress(slidingHeaderOpacity);
  final GlobalKey headerViewport;
  final bool Function() isTransitioning;
  final Object? configuration;

  @override
  bool updateShouldNotify(_AppPageMotionScope oldWidget) =>
      configuration == null || configuration != oldWidget.configuration;
}

class AppPageContentTransition extends StatelessWidget {
  const AppPageContentTransition({
    super.key,
    required this.child,
    this.backgroundColor,
  }) : _builder = null,
       _placeholder = null,
       animatePlaceholder = false,
       holdPlaceholder = false,
       prepared = false,
       isReady = true;

  const AppPageContentTransition.deferred({
    super.key,
    required WidgetBuilder builder,
    required Widget placeholder,
    this.backgroundColor,
    this.isReady = true,
    this.prepared = false,
    this.animatePlaceholder = false,
    this.holdPlaceholder = false,
  }) : child = const SizedBox.shrink(),
       _builder = builder,
       _placeholder = placeholder;

  final Widget child;
  final Color? backgroundColor;

  /// Gates the first content mount; later visits retain the loaded subtree.
  final bool isReady;

  /// A valid cached snapshot may mount in the existing route preparation frame.
  final bool prepared;
  final bool animatePlaceholder;

  /// Keep the placeholder visible while the mounted content finishes loading.
  final bool holdPlaceholder;
  final WidgetBuilder? _builder;
  final Widget? _placeholder;

  @override
  Widget build(BuildContext context) {
    final motion = context
        .dependOnInheritedWidgetOfExactType<_AppPageMotionScope>();
    final body = _builder == null
        ? child
        : AppDeferredContent(
            builder: _builder,
            placeholder: _placeholder!,
            isReady: isReady,
            prepared: prepared,
            animatePlaceholder: animatePlaceholder,
            holdPlaceholder: holdPlaceholder,
          );
    final content = backgroundColor == null
        ? body
        : ColoredBox(color: backgroundColor!, child: body);
    if (motion == null) return content;
    return motion.contentBuilder(context, content);
  }
}

/// Defers the first content mount without applying another page transition.
class AppDeferredContent extends StatefulWidget {
  const AppDeferredContent({
    super.key,
    required this.builder,
    required this.placeholder,
    this.isReady = true,
    this.prepared = false,
    this.animatePlaceholder = false,
    this.holdPlaceholder = false,
  });

  final WidgetBuilder builder;
  final Widget placeholder;
  final bool isReady;
  final bool prepared;
  final bool animatePlaceholder;
  final bool holdPlaceholder;

  @override
  State<AppDeferredContent> createState() => _AppDeferredContentState();
}

class _AppDeferredContentState extends State<AppDeferredContent> {
  final _coordinator = UiInteractionCoordinator.instance;
  late final _commitKey = 'page_content_${identityHashCode(this)}';
  late Builder _content;
  Animation<double>? _routeAnimation;
  bool _firstFrameBuilt = false;
  bool _active = false;
  bool _ready = false;
  bool _commitScheduled = false;

  @override
  void initState() {
    super.initState();
    // Motion changes reuse this element; its own inherited dependencies still
    // rebuild the body when theme or layout inputs change.
    _content = Builder(builder: widget.builder);
    if (widget.prepared && widget.isReady) {
      _ready = true;
      return;
    }
    _coordinator.addListener(_scheduleContent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _firstFrameBuilt = true;
      _scheduleContent();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    final route = ModalRoute.of(context);
    _active =
        TickerMode.valuesOf(context).enabled &&
        (route == null || route.isCurrent);
    final animation = route?.animation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_handleRouteStatus);
      _routeAnimation = animation;
      animation?.addStatusListener(_handleRouteStatus);
    }
    _scheduleContent();
  }

  void _handleRouteStatus(AnimationStatus _) => _scheduleContent();

  @override
  void didUpdateWidget(AppDeferredContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.builder != widget.builder) {
      _content = Builder(builder: widget.builder);
    }
    if (oldWidget.isReady != widget.isReady) _scheduleContent();
  }

  @override
  void deactivate() {
    _active = false;
    _coordinator.cancelCommit(_commitKey);
    _commitScheduled = false;
    _coordinator.removeListener(_scheduleContent);
    _routeAnimation?.removeStatusListener(_handleRouteStatus);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    if (!_ready) {
      _coordinator.addListener(_scheduleContent);
      _routeAnimation?.addStatusListener(_handleRouteStatus);
    }
  }

  bool get _routeReady =>
      _routeAnimation == null ||
      _routeAnimation!.status == AnimationStatus.completed;

  void _scheduleContent() {
    if (!_firstFrameBuilt ||
        !widget.isReady ||
        !_active ||
        !_routeReady ||
        _ready ||
        _commitScheduled) {
      return;
    }
    _commitScheduled = true;
    _coordinator.scheduleCommit(
      key: _commitKey,
      allowDuringScroll: true,
      structural: true,
      commit: () {
        _commitScheduled = false;
        if (!mounted ||
            !widget.isReady ||
            !_active ||
            !_routeReady ||
            _coordinator.isVisualUpdateDeferred) {
          return;
        }
        // Preparing only the shell lets entrance motion start without laying
        // out cached lists. Later visits keep the mounted content and its state.
        setState(() => _ready = true);
        _coordinator.removeListener(_scheduleContent);
        _routeAnimation?.removeStatusListener(_handleRouteStatus);
      },
    );
  }

  @override
  void dispose() {
    _coordinator.cancelCommit(_commitKey);
    _coordinator.removeListener(_scheduleContent);
    _routeAnimation?.removeStatusListener(_handleRouteStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PlaceholderContentTransition(
      showPlaceholder: !_ready || widget.holdPlaceholder,
      maintainContent: _ready && widget.holdPlaceholder,
      placeholder: TickerMode(
        key: const ValueKey('deferred_placeholder'),
        enabled: widget.animatePlaceholder,
        child: widget.placeholder,
      ),
      content: _ready
          ? KeyedSubtree(
              key: const ValueKey('deferred_content'),
              child: _content,
            )
          : const SizedBox.shrink(),
    );
  }
}

// A translucent incoming backdrop would also blur the outgoing controls.
// Only the dominant header samples the backdrop, including during selection.
Animation<double> _headerGlassProgress(Animation<double> opacity) =>
    opacity.drive(CurveTween(curve: const Interval(0.5, 1)));

class _HeaderSwitchGlass extends InheritedWidget {
  const _HeaderSwitchGlass({required this.progress, required super.child});

  final Animation<double> progress;

  @override
  bool updateShouldNotify(_HeaderSwitchGlass oldWidget) =>
      progress != oldWidget.progress;
}

class AppPageHeaderTransition extends StatelessWidget {
  const AppPageHeaderTransition({super.key, required this.child});
  final Widget child;

  static Animation<double>? glassProgressOf(BuildContext context) {
    final switching = context
        .dependOnInheritedWidgetOfExactType<_HeaderSwitchGlass>();
    return switching?.progress ??
        context.dependOnInheritedWidgetOfExactType<_AppPageMotionScope>()
            ?.glassProgress;
  }

  @override
  Widget build(BuildContext context) {
    final motion = context
        .dependOnInheritedWidgetOfExactType<_AppPageMotionScope>();
    // Transparent gaps belong to the header too; stop sibling hit testing
    // without competing with gestures owned by its controls or ancestors.
    final hitRegion = Listener(behavior: HitTestBehavior.opaque, child: child);
    if (motion == null) return hitRegion;
    final header = motion.headerBuilder(context, hitRegion);
    final host = context
        .findAncestorRenderObjectOfType<_RenderPageTransitionHost>();
    if (host == null) return header;
    return _PageHeaderPaint(
      host: host,
      animation: motion.headerAnimation,
      viewport: motion.headerViewport,
      isTransitioning: motion.isTransitioning,
      child: RepaintBoundary(child: header),
    );
  }
}

class _CoveringPageTransition extends StatefulWidget {
  const _CoveringPageTransition({
    required this.contentKey,
    required this.animation,
    required this.secondaryAnimation,
    this.animatePage = true,
    this.slide = true,
    this.separateHeader = false,
    required this.child,
  });

  final GlobalKey contentKey;
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final bool animatePage;
  final bool slide;
  final bool separateHeader;
  final Widget child;

  @override
  State<_CoveringPageTransition> createState() =>
      _CoveringPageTransitionState();
}

class _MultiplyAnimation extends CompoundAnimation<double> {
  _MultiplyAnimation(Animation<double> first, Animation<double> next)
    : super(first: first, next: next);

  @override
  double get value => first.value * next.value;
}

/// Keeps the same physical-pixel alignment while fading and at full opacity.
class AppFadeTransition extends FadeTransition {
  const AppFadeTransition({
    super.key,
    required super.opacity,
    super.alwaysIncludeSemantics,
    super.child,
  });

  @override
  RenderAnimatedOpacity createRenderObject(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.windows
      ? _RenderAlignedOpacity(
          opacity: opacity,
          alwaysIncludeSemantics: alwaysIncludeSemantics,
          alignOpaque: true,
        )
      : super.createRenderObject(context);
}

class AppAnimatedOpacity extends AnimatedOpacity {
  const AppAnimatedOpacity({
    super.key,
    required super.opacity,
    required super.duration,
    super.curve,
    super.onEnd,
    super.alwaysIncludeSemantics,
    super.child,
  });

  @override
  ImplicitlyAnimatedWidgetState<AnimatedOpacity> createState() =>
      _AppAnimatedOpacityState();
}

class _AppAnimatedOpacityState extends ImplicitlyAnimatedWidgetState<AnimatedOpacity> {
  Tween<double>? _opacity;
  late Animation<double> _fade;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _opacity = visitor(
      _opacity,
      widget.opacity,
      (dynamic value) => Tween<double>(begin: value as double),
    ) as Tween<double>?;
  }

  @override
  void didUpdateTweens() => _fade = animation.drive(_opacity!);

  @override
  Widget build(BuildContext context) => AppFadeTransition(
    opacity: _fade,
    alwaysIncludeSemantics: widget.alwaysIncludeSemantics,
    child: widget.child,
  );
}

/// Records the child's layers even at zero opacity so the first visible tick
/// can reuse the paint work from a route's preparation frame.
class AppPreparedFadeTransition extends AppFadeTransition {
  const AppPreparedFadeTransition({
    super.key,
    required super.opacity,
    required super.child,
  });

  @override
  RenderAnimatedOpacity createRenderObject(BuildContext context) =>
      _RenderPreparedOpacity(
        opacity: opacity,
        alignOpaque: Theme.of(context).platform == TargetPlatform.windows,
      );
}

class _RenderAlignedOpacity extends RenderAnimatedOpacity {
  _RenderAlignedOpacity({
    required super.opacity,
    super.alwaysIncludeSemantics,
    required this.alignOpaque,
  });

  final bool alignOpaque;

  @override
  OffsetLayer updateCompositedLayer({
    required covariant OpacityLayer? oldLayer,
  }) {
    return super.updateCompositedLayer(
      oldLayer: oldLayer ?? (alignOpaque ? _PixelAlignedOpacityLayer() : null),
    );
  }
}

class _RenderPreparedOpacity extends _RenderAlignedOpacity {
  _RenderPreparedOpacity({required super.opacity, required super.alignOpaque});

  @override
  bool get isRepaintBoundary => child != null;

  @override
  bool paintsChild(RenderObject child) => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) context.paintChild(child!, offset);
  }
}

class _PixelAlignedOpacityLayer extends OpacityLayer {
  Offset? _lastAlignedOffset;

  static Offset _pixelCorrection(Matrix4 transform, Offset offset) {
    final values = transform.storage;
    final scaleX = values[0];
    final scaleY = values[5];
    if (scaleX == 0 ||
        scaleY == 0 ||
        values[1] != 0 ||
        values[4] != 0 ||
        values[8] != 0 ||
        values[9] != 0 ||
        values[3] != 0 ||
        values[7] != 0 ||
        values[11] != 0 ||
        values[15] != 1) {
      return Offset.zero;
    }
    final x = values[12] + offset.dx * scaleX;
    final y = values[13] + offset.dy * scaleY;
    if (!x.isFinite || !y.isFinite) return Offset.zero;
    return Offset((x.round() - x) / scaleX, (y.round() - y) / scaleY);
  }

  Offset _alignedOffset() {
    final ancestors = <ContainerLayer>[this];
    for (var ancestor = parent; ancestor != null; ancestor = ancestor.parent) {
      ancestors.add(ancestor);
    }
    final transform = Matrix4.identity();
    for (var i = ancestors.length - 1; i > 0; i--) {
      final ancestor = ancestors[i];
      ancestor.applyTransform(ancestors[i - 1], transform);
      if (ancestor is OpacityLayer &&
          (ancestor.alpha != 255 || ancestor is _PixelAlignedOpacityLayer)) {
        final correction = _pixelCorrection(transform, Offset.zero);
        transform.translateByDouble(correction.dx, correction.dy, 0, 1);
      }
    }
    return offset + _pixelCorrection(transform, offset);
  }

  @override
  void updateSubtreeNeedsAddToScene() {
    // A moving or fading ancestor can change the correction without repainting
    // this layer. Invalidate only when the composed offset actually changes.
    if (_lastAlignedOffset != _alignedOffset()) {
      markNeedsAddToScene();
    }
    super.updateSubtreeNeedsAddToScene();
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (firstChild == null) {
      _lastAlignedOffset = null;
      super.addToScene(builder);
      return;
    }
    // Skia rounds the opacity offset only when a raster cache is available.
    // Explicitly align both paths so cached and uncached frames agree. Keep
    // the opaque path as an offset layer so backdrop filters can see behind it.
    final aligned = _alignedOffset();
    _lastAlignedOffset = aligned;
    final realizedAlpha = alpha!;
    final isOpacityLayer = realizedAlpha < 255;
    engineLayer = isOpacityLayer
        ? builder.pushOpacity(
            realizedAlpha,
            offset: aligned,
            oldLayer: _engineLayerIsOpacity
                ? engineLayer as ui.OpacityEngineLayer?
                : null,
          )
        : builder.pushOffset(
            aligned.dx,
            aligned.dy,
            oldLayer: !_engineLayerIsOpacity
                ? engineLayer as ui.OffsetEngineLayer?
                : null,
          );
    _engineLayerIsOpacity = isOpacityLayer;
    addChildrenToScene(builder);
    builder.pop();
  }

  bool _engineLayerIsOpacity = false;
}

const double _kCoveredParallaxFraction = 0.26;
final Expando<AppPreparedPageRoute<dynamic>> _nonSlidingCoverRoute =
    Expando<AppPreparedPageRoute<dynamic>>();
final Expando<AppPreparedPageRoute<dynamic>> _slidingCoverRoute =
    Expando<AppPreparedPageRoute<dynamic>>();

/// Translates its child directly on a composited [TransformLayer] so page and
/// tab slide ticks skip widget builds, layout, and child repaints.
class AppSlideTransition extends SingleChildRenderObjectWidget {
  const AppSlideTransition({
    super.key,
    required this.position,
    this.transformHitTests = true,
    this.textDirection,
    this.isRouteTransition = false,
    super.child,
  });

  final Animation<Offset> position;
  final bool transformHitTests;
  final TextDirection? textDirection;
  final bool isRouteTransition;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAppSlideTransition(
        position: position,
        transformHitTests: transformHitTests,
        textDirection: textDirection,
        isRouteTransition: isRouteTransition,
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderAppSlideTransition)
      ..position = position
      ..transformHitTests = transformHitTests
      ..textDirection = textDirection
      ..isRouteTransition = isRouteTransition;
  }
}

/// Returns [box]'s global origin with enclosing route slide and covered-page
/// parallax translations removed so resting coordinates stay accurate while
/// the route is entering, covered, or returning.
Offset unshiftedPageGlobalOrigin(RenderBox box) {
  var offset = box.localToGlobal(Offset.zero);
  for (RenderObject? node = box.parent; node != null; node = node.parent) {
    if (node is _RenderAppSlideTransition && node.isRouteTransition) {
      final shift = node._resolvedPixelOffset;
      if (shift != Offset.zero) {
        offset -= node.localToGlobal(shift) - node.localToGlobal(Offset.zero);
      }
    }
  }
  return offset;
}

// Internal composited translation scaled by an explicit viewport width (used
// for covered-page parallax and stationary unseparated headers).
class _CompositedOffsetTransition extends SingleChildRenderObjectWidget {
  const _CompositedOffsetTransition({
    required this.position,
    required this.referenceWidth,
    this.transformHitTests = true,
    this.isRouteTransition = false,
    super.child,
  });

  final Animation<Offset> position;
  final double referenceWidth;
  final bool transformHitTests;
  final bool isRouteTransition;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAppSlideTransition(
        position: position,
        referenceWidth: referenceWidth,
        transformHitTests: transformHitTests,
        isRouteTransition: isRouteTransition,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderAppSlideTransition renderObject,
  ) {
    renderObject
      ..position = position
      ..referenceWidth = referenceWidth
      ..transformHitTests = transformHitTests
      ..isRouteTransition = isRouteTransition;
  }
}

class _RenderAppSlideTransition extends RenderProxyBox {
  _RenderAppSlideTransition({
    required Animation<Offset> position,
    double? referenceWidth,
    bool transformHitTests = true,
    TextDirection? textDirection,
    this.isRouteTransition = false,
  }) : _position = position,
       _referenceWidth = referenceWidth,
       _transformHitTests = transformHitTests,
       _textDirection = textDirection;

  Animation<Offset> _position;
  double? _referenceWidth;
  bool _transformHitTests;
  TextDirection? _textDirection;
  bool isRouteTransition;
  Offset _lastTranslation = Offset.zero;

  set position(Animation<Offset> value) {
    if (identical(_position, value)) return;
    if (attached) _position.removeListener(_handlePositionChanged);
    _position = value;
    if (attached) _position.addListener(_handlePositionChanged);
    _handlePositionChanged();
  }

  set referenceWidth(double? value) {
    if (_referenceWidth == value) return;
    _referenceWidth = value;
    _handlePositionChanged();
  }

  set transformHitTests(bool value) {
    _transformHitTests = value;
  }

  set textDirection(TextDirection? value) {
    if (_textDirection == value) return;
    _textDirection = value;
    _handlePositionChanged();
  }

  Offset get _resolvedPixelOffset {
    if (!hasSize) return Offset.zero;
    final offset = _position.value;
    final dx = _textDirection == TextDirection.rtl ? -offset.dx : offset.dx;
    final width = _referenceWidth ?? size.width;
    return Offset(dx * width, offset.dy * size.height);
  }

  void _handlePositionChanged() {
    if (!hasSize) return;
    if (_resolvedPixelOffset == _lastTranslation) return;
    markNeedsCompositedLayerUpdate();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _position.addListener(_handlePositionChanged);
  }

  @override
  void detach() {
    _position.removeListener(_handlePositionChanged);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (_resolvedPixelOffset != _lastTranslation) {
      markNeedsCompositedLayerUpdate();
    }
  }

  @override
  TransformLayer updateCompositedLayer({
    required covariant TransformLayer? oldLayer,
  }) {
    final translation = _resolvedPixelOffset;
    _lastTranslation = translation;
    final TransformLayer updatedLayer = oldLayer ?? TransformLayer();
    updatedLayer.transform = Matrix4.translationValues(
      translation.dx,
      translation.dy,
      0.0,
    );
    return updatedLayer;
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    if (!hasSize) return;
    final offset = _resolvedPixelOffset;
    if (offset != Offset.zero) {
      transform.translateByDouble(offset.dx, offset.dy, 0.0, 1.0);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (child == null) return false;
    if (!_transformHitTests || !hasSize) {
      return super.hitTestChildren(result, position: position);
    }
    final offset = _resolvedPixelOffset;
    if (offset == Offset.zero) {
      return super.hitTestChildren(result, position: position);
    }
    return result.addWithPaintOffset(
      offset: offset,
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child!.hitTest(result, position: transformed),
    );
  }
}

class _NegatedOffsetSumAnimation extends Animation<Offset> {
  _NegatedOffsetSumAnimation({this.primary, this.secondary});

  final Animation<Offset>? primary;
  final Animation<Offset>? secondary;

  @override
  void addListener(VoidCallback listener) {
    primary?.addListener(listener);
    secondary?.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    primary?.removeListener(listener);
    secondary?.removeListener(listener);
  }

  @override
  void addStatusListener(AnimationStatusListener listener) {
    primary?.addStatusListener(listener);
    secondary?.addStatusListener(listener);
  }

  @override
  void removeStatusListener(AnimationStatusListener listener) {
    primary?.removeStatusListener(listener);
    secondary?.removeStatusListener(listener);
  }

  @override
  AnimationStatus get status =>
      primary?.status ?? secondary?.status ?? AnimationStatus.dismissed;

  @override
  Offset get value {
    final dx = (primary?.value.dx ?? 0.0) + (secondary?.value.dx ?? 0.0);
    return Offset(-dx, 0.0);
  }
}

class _SlidingCoverChromePainter extends CustomPainter {
  _SlidingCoverChromePainter({
    required this.scrimOpacity,
    required this.shadowOpacity,
    required Listenable repaint,
  }) : super(repaint: repaint);

  static const double _shadowWidth = 18.0;

  final Animation<double> scrimOpacity;
  final Animation<double> shadowOpacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scrimT = scrimOpacity.value.clamp(0.0, 1.0);
    final shadowT = shadowOpacity.value.clamp(0.0, 1.0);
    if ((scrimT <= 0.0 && shadowT <= 0.0) ||
        (scrimT >= 1.0 && shadowT >= 1.0)) {
      return;
    }
    if (scrimT > 0.0) {
      final scrimAlpha = (0x21 * scrimT).round();
      if (scrimAlpha > 0) {
        canvas.drawRect(
          Offset.zero & size,
          Paint()..color = Color.fromARGB(scrimAlpha, 0, 0, 0),
        );
      }
    }
    if (shadowT > 0.0) {
      final midAlpha = (0x08 * shadowT).round();
      final edgeAlpha = (0x22 * shadowT).round();
      if (edgeAlpha > 0) {
        final shadowLeft = size.width - _shadowWidth;
        final shadowRect = Rect.fromLTWH(
          shadowLeft,
          0.0,
          _shadowWidth,
          size.height,
        );
        canvas.drawRect(
          shadowRect,
          Paint()
            ..shader = ui.Gradient.linear(
              Offset(shadowLeft, 0.0),
              Offset(size.width, 0.0),
              <Color>[
                const Color(0x00000000),
                Color.fromARGB(midAlpha, 0, 0, 0),
                Color.fromARGB(edgeAlpha, 0, 0, 0),
              ],
              const <double>[0.0, 0.55, 1.0],
            ),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_SlidingCoverChromePainter oldDelegate) =>
      oldDelegate.scrimOpacity != scrimOpacity ||
      oldDelegate.shadowOpacity != shadowOpacity;
}

class _CoveringPageTransitionState extends State<_CoveringPageTransition> {
  CurvedAnimation? _motion;
  CurvedAnimation? _secondaryMotion;
  final ProxyAnimation _slideProgress = ProxyAnimation();
  final ProxyAnimation _secondarySlideProgress = ProxyAnimation();
  late final ValueNotifier<Widget> _pageChild;
  final _headerViewport = GlobalKey();
  late Animation<Offset> _position;
  late Animation<Offset> _secondaryPosition;
  late Animation<Offset> _negatedPrimaryPosition;
  late Animation<Offset> _negatedSecondaryPosition;
  late Animation<Offset> _negatedBothPositions;
  late Listenable _chromeRepaintListenable;
  late Animation<double> _opacity;
  late Animation<double> _coveredOpacity;
  late Animation<double> _combinedHeaderOpacity;
  late Listenable _headerAnimation;
  Animation<double>? _routeSecondaryAnimation;
  ModalRoute<dynamic>? _trackedRoute;
  AppPreparedPageRoute<dynamic>? _trackedPreparedRoute;
  AppPreparedPageRoute<dynamic>? _trackedSlidingCoverRoute;
  bool _disableAnimations = false;
  late bool _interactive;
  late bool _tickersActive;
  Widget? _transition;

  bool get _isInteractive =>
      widget.animation.status == AnimationStatus.completed &&
      _secondaryAnimation.status == AnimationStatus.dismissed;

  // Keep tickers active while a newly pushed route covers this settled page so
  // clicked button/option highlights dissipate during the open transition
  // instead of freezing until pop.
  bool get _tickersEnabled =>
      widget.animation.status == AnimationStatus.completed &&
      (_secondaryAnimation.status == AnimationStatus.dismissed ||
          _secondaryAnimation.status == AnimationStatus.forward);

  Animation<double> get _secondaryAnimation =>
      _routeSecondaryAnimation ?? widget.secondaryAnimation;

  final ValueNotifier<int> _headerStatusTick = ValueNotifier<int>(0);

  static bool _isAnimationTransitioning(Animation<double> animation) =>
      animation.isAnimating || (animation.value > 0 && animation.value < 1);

  bool _isHeaderTransitioning() =>
      _isAnimationTransitioning(widget.animation) ||
      _isAnimationTransitioning(_secondaryAnimation);

  bool get _useLinearSlide =>
      (_trackedPreparedRoute?._useLinearSlide.value ?? false) ||
      (_trackedRoute?.popGestureInProgress ?? false);

  bool get _coveredByNonSlidingRoute {
    final route = _trackedRoute;
    if (route == null) return false;
    final nonSliding = _nonSlidingCoverRoute[route];
    return nonSliding != null &&
        !nonSliding._disposed &&
        nonSliding.animation?.status != AnimationStatus.dismissed;
  }

  bool get _useLinearSecondarySlide =>
      _trackedSlidingCoverRoute != null &&
      !_trackedSlidingCoverRoute!._disposed &&
      _trackedSlidingCoverRoute!.animation?.status !=
          AnimationStatus.dismissed &&
      (_trackedSlidingCoverRoute!._useLinearSlide.value ||
          _trackedSlidingCoverRoute!.popGestureInProgress);

  @override
  void initState() {
    super.initState();
    _pageChild = ValueNotifier(widget.child);
    _position = _slideProgress.drive(
      Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero),
    );
    _secondaryPosition = _secondarySlideProgress.drive(
      Tween<Offset>(
        begin: Offset.zero,
        end: const Offset(-_kCoveredParallaxFraction, 0),
      ),
    );
    _negatedPrimaryPosition = _NegatedOffsetSumAnimation(primary: _position);
    _negatedSecondaryPosition = _NegatedOffsetSumAnimation(
      secondary: _secondaryPosition,
    );
    _negatedBothPositions = _NegatedOffsetSumAnimation(
      primary: _position,
      secondary: _secondaryPosition,
    );
    _chromeRepaintListenable = Listenable.merge([
      _slideProgress,
      widget.animation,
    ]);
    _updateAnimations();
    _interactive = _isInteractive;
    _tickersActive = _tickersEnabled;
    widget.animation.addStatusListener(_handleStatusChanged);
    _secondaryAnimation.addStatusListener(_handleStatusChanged);
  }

  void _syncCoverRouteListener() {
    final route = _trackedRoute;
    final nextCover = route == null ? null : _slidingCoverRoute[route];
    final activeCover =
        nextCover != null &&
            !nextCover._disposed &&
            nextCover.animation?.status != AnimationStatus.dismissed
        ? nextCover
        : null;
    if (identical(_trackedSlidingCoverRoute, activeCover)) return;
    _trackedSlidingCoverRoute?._useLinearSlide.removeListener(
      _syncSecondarySlideProgress,
    );
    _trackedSlidingCoverRoute = activeCover;
    activeCover?._useLinearSlide.addListener(_syncSecondarySlideProgress);
  }

  void _syncSlideProgress() {
    final parent = _useLinearSlide ? widget.animation : _motion!;
    if (!identical(_slideProgress.parent, parent)) {
      _slideProgress.parent = parent;
    }
  }

  void _syncSecondarySlideProgress() {
    _syncCoverRouteListener();
    final Animation<double> parent;
    if (_coveredByNonSlidingRoute || _secondaryMotion == null) {
      parent = kAlwaysDismissedAnimation;
    } else if (_useLinearSecondarySlide) {
      parent = _secondaryAnimation;
    } else {
      parent = _secondaryMotion!;
    }
    if (!identical(_secondarySlideProgress.parent, parent)) {
      _secondarySlideProgress.parent = parent;
    }
  }

  void _updateAnimations() {
    _motion?.dispose();
    // Both directions settle with deceleration. CurvedAnimation retains the
    // entrance curve when an unfinished push reverses, avoiding a position jump.
    _motion = CurvedAnimation(
      parent: widget.animation,
      curve: kAppSpringCurve,
      reverseCurve: Curves.easeOutCubic.flipped,
    );
    _syncSlideProgress();
    _opacity = widget.animation.drive(CurveTween(curve: kAppFadeCurve));
    _chromeRepaintListenable = Listenable.merge([
      _slideProgress,
      widget.animation,
    ]);
    _updateHeaderAnimation();
  }

  void _updateHeaderAnimation() {
    _secondaryMotion?.dispose();
    _secondaryMotion = CurvedAnimation(
      parent: _secondaryAnimation,
      curve: kAppSpringCurve,
      reverseCurve: Curves.easeOutCubic.flipped,
    );
    _syncSecondarySlideProgress();
    _coveredOpacity = _secondaryAnimation.drive(
      Tween<double>(begin: 1, end: 0).chain(CurveTween(curve: kAppFadeCurve)),
    );
    _combinedHeaderOpacity = _MultiplyAnimation(_opacity, _coveredOpacity);
    _headerAnimation = Listenable.merge([
      widget.animation,
      _secondaryAnimation,
      _headerStatusTick,
    ]);
  }

  @override
  void didUpdateWidget(_CoveringPageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Flutter refreshes its gesture-listening child wrapper on each route tick.
    // Update that leaf without invalidating the retained motion/activity tree.
    _pageChild.value = widget.child;
    // Material's delegated transition can supply a fresh dismissed proxy on
    // every tick. The route's real secondary animation still owns this page;
    // its proxy must not replace either the listeners or the retained tree.
    final primaryChanged = oldWidget.animation != widget.animation;
    final secondaryChanged =
        _routeSecondaryAnimation == null &&
        oldWidget.secondaryAnimation != widget.secondaryAnimation;
    if (primaryChanged) {
      oldWidget.animation.removeStatusListener(_handleStatusChanged);
      widget.animation.addStatusListener(_handleStatusChanged);
      _updateAnimations();
    } else {
      _syncSlideProgress();
    }
    if (secondaryChanged) {
      oldWidget.secondaryAnimation.removeStatusListener(_handleStatusChanged);
      _secondaryAnimation.addStatusListener(_handleStatusChanged);
      if (!primaryChanged) _updateHeaderAnimation();
    }
    if (primaryChanged || secondaryChanged) {
      _interactive = _isInteractive;
      _tickersActive = _tickersEnabled;
      _transition = null;
    }
    if (oldWidget.animatePage != widget.animatePage ||
        oldWidget.slide != widget.slide ||
        oldWidget.separateHeader != widget.separateHeader ||
        oldWidget.contentKey != widget.contentKey) {
      _transition = null;
    }
  }

  void _handleStatusChanged(AnimationStatus _) {
    _syncSlideProgress();
    _syncSecondarySlideProgress();
    _headerStatusTick.value++;
    final interactive = _isInteractive;
    final tickersActive = _tickersEnabled;
    if (_interactive == interactive && _tickersActive == tickersActive) return;
    setState(() {
      _interactive = interactive;
      _tickersActive = tickersActive;
      _transition = null;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _trackedRoute = route;
    final preparedRoute = route is AppPreparedPageRoute<dynamic> ? route : null;
    if (!identical(_trackedPreparedRoute, preparedRoute)) {
      _trackedPreparedRoute?._useLinearSlide.removeListener(_syncSlideProgress);
      _trackedPreparedRoute = preparedRoute;
      preparedRoute?._useLinearSlide.addListener(_syncSlideProgress);
    }
    _syncSlideProgress();
    _syncSecondarySlideProgress();

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final disableChanged = _disableAnimations != disableAnimations;
    _disableAnimations = disableAnimations;

    // MaterialPageRoute replaces the original secondary animation with a
    // dismissed proxy when it delegates transitions to the incoming route.
    // Read the route's real animation so its header still fades when covered.
    final previousSecondary = _secondaryAnimation;
    final secondaryAnimation = route?.secondaryAnimation;
    _routeSecondaryAnimation = secondaryAnimation;
    final secondaryChanged = !identical(previousSecondary, _secondaryAnimation);
    if (secondaryChanged) {
      previousSecondary.removeStatusListener(_handleStatusChanged);
      _secondaryAnimation.addStatusListener(_handleStatusChanged);
      _interactive = _isInteractive;
      _tickersActive = _tickersEnabled;
    }
    if (secondaryChanged || disableChanged) {
      _updateHeaderAnimation();
      _transition = null;
    }
  }

  @override
  void dispose() {
    _trackedSlidingCoverRoute?._useLinearSlide.removeListener(
      _syncSecondarySlideProgress,
    );
    _trackedSlidingCoverRoute = null;
    _trackedPreparedRoute?._useLinearSlide.removeListener(_syncSlideProgress);
    _trackedPreparedRoute = null;
    _trackedRoute = null;
    widget.animation.removeStatusListener(_handleStatusChanged);
    _secondaryAnimation.removeStatusListener(_handleStatusChanged);
    _slideProgress.parent = null;
    _secondarySlideProgress.parent = null;
    _motion?.dispose();
    _secondaryMotion?.dispose();
    _headerStatusTick.dispose();
    _pageChild.dispose();
    super.dispose();
  }

  Widget _wrapSlidingCoverChrome(double viewportWidth, Widget child) {
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        if (viewportWidth > 0)
          Positioned(
            left: -viewportWidth,
            top: 0,
            bottom: 0,
            width: viewportWidth,
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _SlidingCoverChromePainter(
                    scrimOpacity: _slideProgress,
                    shadowOpacity: _slideProgress,
                    repaint: _chromeRepaintListenable,
                  ),
                ),
              ),
            ),
          ),
        child,
      ],
    );
  }

  Widget _wrapSecondaryParallax(double viewportWidth, Widget child) {
    if (viewportWidth <= 0) return child;
    return _CompositedOffsetTransition(
      position: _secondaryPosition,
      referenceWidth: viewportWidth,
      transformHitTests: false,
      isRouteTransition: true,
      child: child,
    );
  }

  Widget _buildTransition() => buildAppPageActivity(
    ClipRect(
      key: _headerViewport,
      child: LayoutBuilder(builder: _buildPage),
    ),
    interactive: _interactive,
    tickersEnabled: _tickersActive,
  );

  Widget _buildPage(BuildContext context, BoxConstraints constraints) {
    final animatePage =
        widget.animatePage && !MediaQuery.disableAnimationsOf(context);
    final parallaxEnabled = !MediaQuery.disableAnimationsOf(context);
    final page = _AppPageMotionScope(
      key: widget.contentKey,
      headerAnimation: _headerAnimation,
      slidingHeaderOpacity: animatePage && widget.slide
          ? _combinedHeaderOpacity
          : _coveredOpacity,
      headerViewport: _headerViewport,
      isTransitioning: _isHeaderTransitioning,
      configuration: (
        widget.animation,
        _secondaryAnimation,
        constraints.maxWidth,
        animatePage,
        widget.slide,
        widget.separateHeader,
      ),
      contentBuilder: (context, content) {
        final body = RepaintBoundary(child: content);
        final Widget parallaxBody = widget.separateHeader && parallaxEnabled
            ? _wrapSecondaryParallax(constraints.maxWidth, body)
            : body;
        if (!widget.separateHeader || !animatePage) return parallaxBody;
        if (!widget.slide) {
          return AppFadeTransition(opacity: _opacity, child: parallaxBody);
        }
        return AppSlideTransition(
          position: _position,
          isRouteTransition: true,
          child: _wrapSlidingCoverChrome(constraints.maxWidth, parallaxBody),
        );
      },
      headerBuilder: (context, header) {
        final primarySlides = animatePage && widget.slide;
        final needsSlideOffset =
            !widget.separateHeader && (primarySlides || parallaxEnabled);
        final boundaryHeader = RepaintBoundary(child: header);
        final Widget fadedHeader;
        if (!animatePage || (!widget.slide && !widget.separateHeader)) {
          fadedHeader = AppFadeTransition(
            opacity: _coveredOpacity,
            child: boundaryHeader,
          );
        } else {
          fadedHeader = AppPreparedFadeTransition(
            opacity: _combinedHeaderOpacity,
            child: boundaryHeader,
          );
        }
        if (!needsSlideOffset) {
          return fadedHeader;
        }
        // Unseparated pages slide as a whole; keep their header in place
        // while its own opacity follows the route instead of the body.
        final counterPosition = primarySlides && parallaxEnabled
            ? _negatedBothPositions
            : primarySlides
            ? _negatedPrimaryPosition
            : _negatedSecondaryPosition;
        return _CompositedOffsetTransition(
          position: counterPosition,
          referenceWidth: constraints.maxWidth,
          child: fadedHeader,
        );
      },
      child: ValueListenableBuilder<Widget>(
        valueListenable: _pageChild,
        builder: (_, child, _) => child,
      ),
    );
    if (widget.separateHeader) return page;
    final Widget parallaxPage = parallaxEnabled
        ? _wrapSecondaryParallax(
            constraints.maxWidth,
            RepaintBoundary(child: page),
          )
        : RepaintBoundary(child: page);
    if (!animatePage) return parallaxPage;
    return widget.slide
        ? AppSlideTransition(
            position: _position,
            isRouteTransition: true,
            child: _wrapSlidingCoverChrome(constraints.maxWidth, parallaxPage),
          )
        : AppPreparedFadeTransition(
            opacity: _opacity,
            child: parallaxPage,
          );
  }

  @override
  Widget build(BuildContext context) {
    // Route builders run on every tick. Reuse the region tree and animations;
    // only its transform/opacity render objects need animation updates.
    return AppRootPageFrame.wrap(context, _transition ??= _buildTransition());
  }
}

Widget buildAppPageActivity(
  Widget child, {
  required bool interactive,
  bool? tickersEnabled,
}) {
  return TickerMode(
    enabled: tickersEnabled ?? interactive,
    child: ExcludeFocus(
      excluding: !interactive,
      child: ExcludeSemantics(
        excluding: !interactive,
        child: IgnorePointer(ignoring: !interactive, child: child),
      ),
    ),
  );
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

class AppHeaderTransition extends StatefulWidget {
  const AppHeaderTransition({
    super.key,
    required this.child,
    this.showBackground = true,
  });

  final Widget child;
  final bool showBackground;

  @override
  State<AppHeaderTransition> createState() => _AppHeaderTransitionState();
}

class _AppHeaderTransitionState extends State<AppHeaderTransition>
    with SingleTickerProviderStateMixin {
  static Widget _fadeHeader(Widget child, Animation<double> animation) {
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    // Keep the Windows fade at the header's pixel-aligned paint origin.
    final header = windows
        ? AppPageHeaderTransition(
            child: AppPreparedFadeTransition(opacity: animation, child: child),
          )
        : FadeTransition(
            opacity: animation,
            child: AppPageHeaderTransition(child: child),
          );
    return Builder(
      builder: (context) {
        final page = context
            .dependOnInheritedWidgetOfExactType<_AppPageMotionScope>()
            ?.slidingHeaderOpacity;
        final opacity = page == null
            ? animation
            : _MultiplyAnimation(page, animation);
        return _HeaderSwitchGlass(
          progress: _headerGlassProgress(opacity),
          child: header,
        );
      },
    );
  }

  AnimationController? _heightController;
  _RenderHeaderSwitchHeightBox? _heightBox;
  double? _fromHeight;

  void _handleStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _fromHeight = null;
      _heightBox?.updateTransition(fromHeight: null, progress: 1.0);
    }
  }

  void _handleTick() {
    final controller = _heightController;
    final fromHeight = _fromHeight;
    if (controller == null || fromHeight == null) return;
    _heightBox?.updateTransition(
      fromHeight: fromHeight,
      progress: kAppFadeCurve.transform(controller.value),
    );
  }

  @override
  void didUpdateWidget(covariant AppHeaderTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!Widget.canUpdate(oldWidget.child, widget.child)) {
      final box = _heightBox;
      final reduceMotion = MediaQuery.disableAnimationsOf(context);
      if (!reduceMotion && box != null && box.hasSize) {
        _fromHeight = box.size.height;
        final controller = _heightController ??=
            AnimationController(vsync: this, duration: kAppFadeDuration)
              ..addListener(_handleTick)
              ..addStatusListener(_handleStatusChanged);
        controller.duration = kAppFadeDuration;
        controller.forward(from: 0.0);
        box.updateTransition(fromHeight: _fromHeight, progress: 0.0);
      } else {
        _fromHeight = null;
        _heightController?.stop();
        box?.updateTransition(fromHeight: null, progress: 1.0);
      }
    }
  }

  @override
  void dispose() {
    _heightBox = null;
    _heightController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : kAppFadeDuration;
    final controls = AnimatedSwitcher(
      duration: duration,
      switchInCurve: kAppFadeCurve,
      switchOutCurve: kAppFadeCurve,
      transitionBuilder: _fadeHeader,
      // Only the current header sets the target height. A taller outgoing
      // header must not postpone shrinking until its fade completes.
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.passthrough,
        alignment: Alignment.topLeft,
        clipBehavior: Clip.none,
        children: [
          for (final previous in previousChildren)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ExcludeSemantics(child: IgnorePointer(child: previous)),
            ),
          ?currentChild,
        ],
      ),
      child: widget.child,
    );
    // Only animate height while switching between distinct headers (e.g.
    // browse <-> batch selection). Scroll-driven TopPageHeader collapse
    // already animates frame-by-frame with the scroll offset.
    final progress = _heightController != null
        ? kAppFadeCurve.transform(_heightController!.value)
        : 1.0;
    return Stack(
      fit: StackFit.passthrough,
      alignment: Alignment.topLeft,
      children: [
        if (widget.showBackground)
          const Positioned.fill(
            child: AppPageHeaderTransition(
              child: RepaintBoundary(
                child: AppEdgeFadeMask(
                  direction: AppEdgeFadeDirection.towardTop,
                ),
              ),
            ),
          ),
        _HeaderSwitchHeightBox(
          fromHeight: duration == Duration.zero ? null : _fromHeight,
          progress: progress,
          devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
          onAttach: (box) => _heightBox = box,
          child: controls,
        ),
      ],
    );
  }
}

class _HeaderSwitchHeightBox extends SingleChildRenderObjectWidget {
  const _HeaderSwitchHeightBox({
    required this.fromHeight,
    required this.progress,
    required this.devicePixelRatio,
    required this.onAttach,
    required super.child,
  });

  final double? fromHeight;
  final double progress;
  final double devicePixelRatio;
  final ValueChanged<_RenderHeaderSwitchHeightBox> onAttach;

  @override
  _RenderHeaderSwitchHeightBox createRenderObject(BuildContext context) {
    final box = _RenderHeaderSwitchHeightBox(
      fromHeight: fromHeight,
      progress: progress,
      devicePixelRatio: devicePixelRatio,
    );
    onAttach(box);
    return box;
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeaderSwitchHeightBox renderObject,
  ) {
    onAttach(renderObject);
    renderObject.updateTransition(
      fromHeight: fromHeight,
      progress: progress,
      devicePixelRatio: devicePixelRatio,
    );
  }
}

class _RenderHeaderSwitchHeightBox extends RenderShiftedBox {
  _RenderHeaderSwitchHeightBox({
    required double? fromHeight,
    required double progress,
    required double devicePixelRatio,
  }) : _fromHeight = fromHeight,
       _progress = progress,
       _devicePixelRatio = devicePixelRatio,
       super(null);

  double? _fromHeight;
  double _progress;
  double _devicePixelRatio;
  bool _heightChanges = false;

  void updateTransition({
    required double? fromHeight,
    required double progress,
    double? devicePixelRatio,
  }) {
    final nextDpr = devicePixelRatio ?? _devicePixelRatio;
    if (_fromHeight == fromHeight &&
        _progress == progress &&
        _devicePixelRatio == nextDpr) {
      return;
    }
    final needsLayout =
        _heightChanges ||
        _fromHeight != fromHeight ||
        _devicePixelRatio != nextDpr;
    _fromHeight = fromHeight;
    _progress = progress;
    _devicePixelRatio = nextDpr;
    if (needsLayout) markNeedsLayout();
  }

  @override
  void performLayout() {
    final target = child;
    if (target == null) {
      size = constraints.smallest;
      return;
    }
    target.layout(constraints, parentUsesSize: true);
    final parentData = target.parentData! as BoxParentData;
    parentData.offset = Offset.zero;
    final fromHeight = _fromHeight;
    _heightChanges = fromHeight != null && fromHeight != target.size.height;
    if (!_heightChanges || fromHeight == null || _progress >= 1.0) {
      size = target.size;
      return;
    }
    final rawHeight = fromHeight + (target.size.height - fromHeight) * _progress;
    final dpr = _devicePixelRatio > 0 ? _devicePixelRatio : 1.0;
    final height = (rawHeight * dpr).roundToDouble() / dpr;
    size = constraints.constrain(Size(target.size.width, height));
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

class SecondaryOverlayConfig {
  const SecondaryOverlayConfig({
    this.backgroundOpacity = 0.52,
    this.transitionDuration = kAppOverlayDuration,
    this.reverseTransitionDuration = kAppOverlayDuration,
    this.curve = kAppSpringCurve,
    this.reverseCurve = Curves.easeInCubic,
  });

  final double backgroundOpacity;
  final Duration transitionDuration;
  final Duration reverseTransitionDuration;
  final Curve curve;
  final Curve reverseCurve;

  Color scrimColor(BuildContext context, double progress) {
    return Theme.of(context).colorScheme.scrim.withValues(
      alpha: backgroundOpacity * progress.clamp(0.0, 1.0),
    );
  }
}

const kSecondaryOverlayConfig = SecondaryOverlayConfig();

AnimationStyle appExpansionAnimationStyle(BuildContext context) {
  if (MediaQuery.disableAnimationsOf(context)) {
    return AnimationStyle.noAnimation;
  }
  return const AnimationStyle(
    duration: kAppMotionStandard,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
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

Widget buildAppScaleFadeTransition({
  required BuildContext context,
  required Animation<double> animation,
  required Widget child,
  double beginScale = 0.94,
  Alignment alignment = Alignment.center,
  Curve curve = kAppFadeCurve,
  Curve reverseCurve = kAppFadeCurve,
}) {
  if (MediaQuery.disableAnimationsOf(context)) return child;
  return _AppFadeTransition(
    animation: animation,
    curve: curve,
    reverseCurve: reverseCurve,
    beginScale: AppInteractionEffects.of(context).animateDecorativeScale
        ? beginScale
        : null,
    alignment: alignment,
    child: child,
  );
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

// The route can outlive many parent rebuilds. Own its curve listener here,
// rather than adding another listener each time a transition is built.
class _AppFadeTransition extends StatefulWidget {
  const _AppFadeTransition({
    required this.animation,
    required this.curve,
    required this.reverseCurve,
    required this.child,
    this.beginScale,
    this.alignment = Alignment.center,
  });

  final Animation<double> animation;
  final Curve curve;
  final Curve reverseCurve;
  final double? beginScale;
  final Alignment alignment;
  final Widget child;

  @override
  State<_AppFadeTransition> createState() => _AppFadeTransitionState();
}

class _AppFadeTransitionState extends State<_AppFadeTransition> {
  CurvedAnimation? _curved;
  late Animation<double> _opacity;
  Animation<double>? _scale;

  @override
  void initState() {
    super.initState();
    _updateAnimations();
  }

  void _updateAnimations() {
    _curved?.dispose();
    _curved = widget.curve == widget.reverseCurve
        ? null
        : CurvedAnimation(
            parent: widget.animation,
            curve: widget.curve,
            reverseCurve: widget.reverseCurve,
          );
    _opacity =
        _curved ?? widget.animation.drive(CurveTween(curve: widget.curve));
    _updateScale();
  }

  void _updateScale() {
    _scale = widget.beginScale == null
        ? null
        : _opacity.drive(Tween<double>(begin: widget.beginScale!, end: 1));
  }

  @override
  void didUpdateWidget(_AppFadeTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _updateAnimations();
    } else if (oldWidget.curve != widget.curve ||
        oldWidget.reverseCurve != widget.reverseCurve) {
      if (_curved != null && widget.curve != widget.reverseCurve) {
        // Retain CurvedAnimation's direction while an early dismissal reverses.
        _curved!.curve = widget.curve;
        _curved!.reverseCurve = widget.reverseCurve;
        _updateScale();
      } else {
        _updateAnimations();
      }
    } else if (oldWidget.beginScale != widget.beginScale) {
      _updateScale();
    }
  }

  @override
  void dispose() {
    _curved?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppFadeTransition(
    opacity: _opacity,
    child: _scale == null
        ? widget.child
        : ScaleTransition(
            scale: _scale!,
            alignment: widget.alignment,
            child: RepaintBoundary(child: widget.child),
          ),
  );
}

class AppFadeThroughIndexedStack extends StatefulWidget {
  const AppFadeThroughIndexedStack.lazy({
    super.key,
    required this.indexListenable,
    required this.itemCount,
    required this.itemBuilder,
    this.wrapItem,
    this.itemIds,
    this.contentRevision,
    this.separateHeader = false,
    this.prepareAdjacentPages = false,
    this.prepareUnvisitedPages = false,
    this.duration = kAppFadeDuration,
    this.onIndexSelected,
    this.onDragPositionChanged,
    this.onTransitionCompleted,
  });

  final ValueListenable<int> indexListenable;
  int get index => indexListenable.value;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// Receives true for items that are visible or preparing to become visible.
  final Widget Function(Widget child, bool visible)? wrapItem;

  /// Stable identities for items that can move when the destination list changes.
  final List<Object>? itemIds;

  /// Changed builder inputs are applied when retained pages become visible.
  /// Leave null to keep the initial widgets across parent rebuilds.
  final Object? contentRevision;
  final bool separateHeader;

  /// Prepares adjacent swipe destinations one at a time during UI idle.
  final bool prepareAdjacentPages;

  /// Prepares unvisited destinations after the neighboring ones during UI idle.
  final bool prepareUnvisitedPages;

  final Duration duration;
  final ValueChanged<int>? onIndexSelected;
  final ValueChanged<double?>? onDragPositionChanged;
  final ValueChanged<int>? onTransitionCompleted;

  @override
  State<AppFadeThroughIndexedStack> createState() =>
      _AppFadeThroughIndexedStackState();
}

class _AppFadeThroughIndexedStackState extends State<AppFadeThroughIndexedStack>
    with SingleTickerProviderStateMixin {
  static final SpringDescription _swipeSpring =
      SpringDescription.withDampingRatio(mass: 1.0, stiffness: 520.0);

  late final AnimationController _controller;
  final ProxyAnimation _progress = ProxyAnimation();
  late Animation<double> _headerProgress;
  late Animation<double> _reverseProgress;
  late final List<Animation<Offset>> _incomingPositions;
  late final List<Animation<Offset>> _outgoingPositions;
  late int _currentIndex;
  late int _targetIndex;
  int _transitionDirection = 1;
  bool _isAnimating = false;
  bool _isDragging = false;
  double _dragDeltaPx = 0.0;
  final ValueNotifier<Offset> _rubberBandOffset = ValueNotifier(Offset.zero);
  late final Animation<Offset> _rubberBandAnimation =
      Animation.fromValueListenable(_rubberBandOffset);
  double _rubberBandStart = 0.0;
  int? _completingSwipeTarget;
  double? _lastNotifiedDragPosition;
  late List<Widget?> _lazyChildren;
  final Set<int> _dirtyChildren = {};
  late List<GlobalKey> _pageKeys;
  final Object _transitionInteraction = Object();
  final _headerViewport = GlobalKey();
  Listenable? _cachedParentHeaderAnimation;
  Listenable? _cachedMergedHeaderAnimation;
  final Set<int> _preparedPages = {};
  BoxConstraints? _preparedConstraints;
  int? _pendingIndex;
  int? _warmingIndex;
  late final String _pageWarmupKey = 'swipe_prepare_${identityHashCode(this)}';

  int get _itemCount => widget.itemCount;

  @override
  void initState() {
    super.initState();
    _currentIndex = _safeIndex(widget.indexListenable.value);
    _targetIndex = _currentIndex;
    _lazyChildren = List<Widget?>.filled(_itemCount, null);
    _pageKeys = List<GlobalKey>.generate(_itemCount, (_) => GlobalKey());
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      reverseDuration: widget.duration,
    )..addStatusListener(_handleStatusChanged);
    _controller.value = 1;
    _usePageSwitchCurve();
    _incomingPositions = [
      for (final direction in [-1.0, 1.0])
        _progress.drive(Tween(begin: Offset(direction, 0), end: Offset.zero)),
    ];
    _outgoingPositions = [
      for (final direction in [-1.0, 1.0])
        _progress.drive(Tween(begin: Offset.zero, end: Offset(-direction, 0))),
    ];
    widget.indexListenable.addListener(_handleIndexChanged);
  }

  @override
  void didUpdateWidget(covariant AppFadeThroughIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
      _controller.reverseDuration = widget.duration;
    }
    if (!identical(oldWidget.indexListenable, widget.indexListenable)) {
      oldWidget.indexListenable.removeListener(_handleIndexChanged);
      widget.indexListenable.addListener(_handleIndexChanged);
    }
    final itemsChanged =
        _itemCount != oldWidget.itemCount ||
        !listEquals(widget.itemIds, oldWidget.itemIds);
    if (itemsChanged) {
      _resetLazyChildren(oldWidget);
    } else if (widget.contentRevision != oldWidget.contentRevision) {
      for (var index = 0; index < _itemCount; index++) {
        if (_lazyChildren[index] != null) {
          _dirtyChildren.add(index);
          _preparedPages.remove(index);
        }
      }
    }
    if (!itemsChanged &&
        !identical(oldWidget.indexListenable, widget.indexListenable)) {
      _syncIndexChanged(inBuild: true);
    }
    if (widget.duration == Duration.zero &&
        (_isAnimating || _pendingIndex != null)) {
      _switchImmediately(
        _safeIndex(widget.indexListenable.value),
        inBuild: true,
      );
    }
    if (!widget.prepareAdjacentPages) _warmingIndex = null;
    _scheduleIdlePagePreparation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Hidden stacks have muted tickers. Finish immediately so a restore or
    // enclosing navigation cannot leave the global navigation lock held.
    if ((!TickerMode.valuesOf(context).enabled ||
            MediaQuery.disableAnimationsOf(context)) &&
        (_isAnimating || _isDragging || _pendingIndex != null)) {
      _switchImmediately(
        _safeIndex(widget.indexListenable.value),
        inBuild: true,
      );
    }
    if (!_animateSwipeEnabled) _warmingIndex = null;
    _scheduleIdlePagePreparation();
  }

  bool get _isInBuildPhase =>
      SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks;

  void _notifyDragPosition(double? value, {bool deferIfBuilding = false}) {
    if (_lastNotifiedDragPosition == value) return;
    _lastNotifiedDragPosition = value;
    if (deferIfBuilding || _isInBuildPhase) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _lastNotifiedDragPosition != value) return;
        widget.onDragPositionChanged?.call(value);
      });
      return;
    }
    widget.onDragPositionChanged?.call(value);
  }

  void _notifyTransitionCompleted(int index, {bool deferIfBuilding = false}) {
    if (deferIfBuilding || _isInBuildPhase) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _isAnimating ||
            _pendingIndex != null ||
            _currentIndex != index) {
          return;
        }
        widget.onTransitionCompleted?.call(index);
      });
      return;
    }
    widget.onTransitionCompleted?.call(index);
  }

  void _clearSwipeState({bool deferNotifications = false}) {
    _isDragging = false;
    _dragDeltaPx = 0.0;
    _rubberBandStart = 0.0;
    _completingSwipeTarget = null;
    if (deferNotifications || _isInBuildPhase) {
      if (_rubberBandOffset.value != Offset.zero) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _isDragging || _rubberBandStart != 0.0) return;
          _rubberBandOffset.value = Offset.zero;
        });
      }
      _notifyDragPosition(null, deferIfBuilding: true);
      return;
    }
    _rubberBandOffset.value = Offset.zero;
    _notifyDragPosition(null);
  }

  void _switchImmediately(int index, {bool inBuild = false}) {
    _controller.stop();
    _clearSwipeState(deferNotifications: inBuild);
    void applyState() {
      _pendingIndex = null;
      _warmingIndex = null;
      _currentIndex = index;
      _targetIndex = index;
      _isAnimating = false;
      _controller.value = 1;
    }

    if (inBuild) {
      applyState();
    } else {
      setState(applyState);
    }
    _notifyTransitionCompleted(index, deferIfBuilding: inBuild);
    UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
  }

  void _resetLazyChildren(AppFadeThroughIndexedStack oldWidget) {
    final previousKeys = _pageKeys;
    final previousChildren = _lazyChildren;
    final previousIndices = <Object, int>{
      for (var index = 0; index < previousChildren.length; index++)
        (oldWidget.itemIds?[index] ?? index): index,
    };
    final indices = List<int?>.generate(
      _itemCount,
      (index) => previousIndices[widget.itemIds?[index] ?? index],
    );
    _lazyChildren = List<Widget?>.generate(_itemCount, (index) {
      final previousIndex = indices[index];
      return previousIndex != null && previousChildren[previousIndex] != null
          ? widget.itemBuilder(context, index)
          : null;
    });
    _pageKeys = List<GlobalKey>.generate(_itemCount, (index) {
      final previousIndex = indices[index];
      return previousIndex == null ? GlobalKey() : previousKeys[previousIndex];
    });
    _controller.stop();
    _clearSwipeState(deferNotifications: true);
    _dirtyChildren.clear();
    _pendingIndex = null;
    _warmingIndex = null;
    _preparedPages.removeWhere(
      (index) => index >= _itemCount || indices[index] != index,
    );
    _isAnimating = false;
    _currentIndex = _safeIndex(widget.indexListenable.value);
    _targetIndex = _currentIndex;
    _controller.value = 1;
    UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
    _notifyTransitionCompleted(_currentIndex, deferIfBuilding: true);
  }

  int _safeIndex(int index) {
    if (_itemCount == 0) return 0;
    return index.clamp(0, _itemCount - 1);
  }

  bool get _animateSwipeEnabled =>
      widget.duration > Duration.zero &&
      TickerMode.getValuesNotifier(context).value.enabled &&
      !MediaQuery.disableAnimationsOf(context);

  void _usePageSwitchCurve() {
    _headerProgress = _controller.drive(CurveTween(curve: kAppSpringCurve));
    _progress.parent = _headerProgress;
    _reverseProgress = ReverseAnimation(_headerProgress);
  }

  void _animatePageSwitch() {
    _usePageSwitchCurve();
    if (_preparedPages.contains(_targetIndex)) {
      _controller.forward(from: 0);
    } else {
      _controller.animateWith(
        _PreparedPageSimulation(
          duration: widget.duration,
          isPrepared: () => _preparedPages.contains(_targetIndex),
        ),
      );
    }
  }

  bool get _canPreparePageInIdle =>
      widget.prepareAdjacentPages &&
      widget.onIndexSelected != null &&
      _animateSwipeEnabled &&
      !_isAnimating &&
      !_isDragging &&
      _pendingIndex == null &&
      _warmingIndex == null;

  int? _pageToPrepare() {
    for (final index in [_currentIndex + 1, _currentIndex - 1]) {
      if (index >= 0 && index < _itemCount && !_preparedPages.contains(index)) {
        return index;
      }
    }
    if (widget.prepareUnvisitedPages) {
      for (var index = 0; index < _itemCount; index++) {
        if (index != _currentIndex && _lazyChildren[index] == null) return index;
      }
    }
    return null;
  }

  void _scheduleIdlePagePreparation() {
    if (!_canPreparePageInIdle || _pageToPrepare() == null) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _pageWarmupKey,
      priority: 150,
      structural: true,
      commit: () {
        if (!mounted || !_canPreparePageInIdle) return;
        if (_pageToPrepare() case final index?) {
          setState(() => _warmingIndex = index);
        }
      },
    );
  }

  double get _viewportWidth {
    final renderObject = context.findRenderObject();
    return renderObject is RenderBox && renderObject.hasSize
        ? renderObject.size.width
        : 0.0;
  }

  bool _canStartHorizontalSwipe() =>
      mounted &&
      widget.onIndexSelected != null &&
      _itemCount > 1 &&
      !_isAnimating &&
      !_isDragging &&
      _pendingIndex == null &&
      UiInteractionCoordinator.instance.navigationInputAllowed.value;

  void _handleHorizontalSwipeStart() {
    if (!_canStartHorizontalSwipe()) return;
    _completingSwipeTarget = null;
    _dragDeltaPx = 0.0;
    _rubberBandOffset.value = Offset.zero;
    _rubberBandStart = 0.0;
    if (!_animateSwipeEnabled) {
      setState(() => _isDragging = true);
      return;
    }
    _progress.parent = _controller;
    _headerProgress = _controller;
    _reverseProgress = ReverseAnimation(_headerProgress);
    _controller.value = 0;
    UiInteractionCoordinator.instance.beginNavigation(
      _transitionInteraction,
      lockInput: false,
    );
    setState(() {
      _warmingIndex = null;
      _isDragging = true;
      _targetIndex = _currentIndex;
    });
  }

  void _handleHorizontalSwipeUpdate(double deltaDx) {
    if (!_isDragging || !mounted) return;
    _dragDeltaPx += deltaDx;
    if (!_animateSwipeEnabled) return;
    final width = _viewportWidth;
    if (width <= 0) return;

    final rawFraction = -_dragDeltaPx / width;
    final direction = rawFraction >= 0 ? 1 : -1;
    final candidate = _currentIndex + direction;
    if (candidate < 0 || candidate >= _itemCount) {
      final overscroll = rawFraction.abs();
      final damped = -direction * 0.16 * (1.0 - math.exp(-overscroll * 3.5));
      _notifyDragPosition(_currentIndex.toDouble());
      _controller.value = 0;
      _rubberBandOffset.value = Offset(damped, 0);
      if (_targetIndex != _currentIndex) {
        setState(() {
          _targetIndex = _currentIndex;
        });
      }
      return;
    }

    final progress = rawFraction.abs().clamp(0.0, 1.0);
    final needsStateUpdate =
        _targetIndex != candidate || _transitionDirection != direction;
    _rubberBandOffset.value = Offset.zero;
    _notifyDragPosition(
      (_currentIndex + direction * progress).clamp(
        0.0,
        (_itemCount - 1).toDouble(),
      ),
    );
    // A cold destination gets its layout frame at zero progress. The next
    // visible frame catches up to the drag with both pages already laid out.
    final visibleProgress = _preparedPages.contains(candidate) ? progress : 0.0;
    if (_controller.value != visibleProgress) {
      _controller.value = visibleProgress;
    }
    if (needsStateUpdate) {
      setState(() {
        _targetIndex = candidate;
        _transitionDirection = direction;
      });
    }
  }

  void _handleHorizontalSwipeEnd(
    double velocityPxPerSec, {
    bool cancelled = false,
    int? selectedIndex,
  }) {
    if (!_isDragging || !mounted) return;
    _notifyDragPosition(null);
    final width = _viewportWidth;
    if (!_animateSwipeEnabled || width <= 0) {
      final rawFraction = width > 0 ? -_dragDeltaPx / width : 0.0;
      final vFraction = width > 0 ? -velocityPxPerSec / width : 0.0;
      var direction = 0;
      if (!cancelled && vFraction.abs() >= 1.2) {
        direction = vFraction > 0 ? 1 : -1;
      } else if (!cancelled && rawFraction.abs() >= 0.35) {
        direction = rawFraction > 0 ? 1 : -1;
      }
      final next = (_currentIndex + direction).clamp(0, _itemCount - 1);
      setState(() {
        _isDragging = false;
        _dragDeltaPx = 0.0;
        _rubberBandOffset.value = Offset.zero;
        _targetIndex = _currentIndex;
      });
      if (next != _currentIndex) {
        widget.onIndexSelected?.call(next);
      }
      UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
      return;
    }

    if (_targetIndex == _currentIndex) {
      final currentRubberBand = _rubberBandOffset.value.dx;
      if (currentRubberBand.abs() < 0.001) {
        setState(() {
          _isDragging = false;
          _dragDeltaPx = 0.0;
          _rubberBandOffset.value = Offset.zero;
          _controller.value = 1;
        });
        UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
        _scheduleIdlePagePreparation();
        return;
      }
      _rubberBandStart = currentRubberBand;
      _completingSwipeTarget = _currentIndex;
      setState(() {
        _isDragging = false;
        _dragDeltaPx = 0.0;
        _rubberBandOffset.value = Offset.zero;
        _isAnimating = true;
      });
      _controller.animateWith(
        SpringSimulation(
          _swipeSpring,
          1.0,
          0.0,
          0.0,
          tolerance: const Tolerance(velocity: 0.01),
        ),
      );
      return;
    }

    final p = _controller.value.clamp(0.0, 1.0);
    final targetPrepared = _preparedPages.contains(_targetIndex);
    final dragProgress = targetPrepared
        ? p
        : (_dragDeltaPx / width).abs().clamp(0.0, 1.0);
    final vProgress = (-velocityPxPerSec * _transitionDirection) / width;
    final shouldCommit =
        !cancelled &&
        (vProgress >= 1.2 || (dragProgress >= 0.35 && vProgress > -0.6));
    var commitTarget =
        selectedIndex ?? (shouldCommit ? _targetIndex : _currentIndex);
    setState(() {
      _isDragging = false;
      _dragDeltaPx = 0.0;
      _rubberBandOffset.value = Offset.zero;
      _rubberBandStart = 0.0;
      _isAnimating = true;
      _completingSwipeTarget = commitTarget;
    });
    if (selectedIndex == null &&
        shouldCommit &&
        widget.onIndexSelected != null) {
      widget.onIndexSelected!(commitTarget);
      if (!mounted) return;
      if (widget.indexListenable.value != commitTarget) {
        commitTarget = _currentIndex;
        _completingSwipeTarget = _currentIndex;
      }
    }
    final endValue = commitTarget == _targetIndex ? 1.0 : 0.0;
    if (!targetPrepared) {
      // The entire gesture can arrive before the layout frame is drawn.
      if (endValue == 0) {
        _completeTransition(commitTarget);
      } else {
        _animatePageSwitch();
      }
      return;
    }
    _controller.animateWith(
      _PageSwipeSpringSimulation(
        _swipeSpring,
        p,
        endValue,
        vProgress.clamp(-8.0, 8.0),
      ),
    );
  }

  void _handleHorizontalSwipeCancel() =>
      _handleHorizontalSwipeEnd(0.0, cancelled: true);

  void _handleIndexChanged() => _syncIndexChanged();

  void _syncIndexChanged({bool inBuild = false}) {
    if (!mounted || _itemCount == 0) return;
    void applyState(VoidCallback update) {
      if (inBuild) {
        update();
      } else {
        setState(update);
      }
    }

    final nextIndex = _safeIndex(widget.indexListenable.value);
    if (_isDragging) {
      if (nextIndex == _targetIndex &&
          nextIndex != _currentIndex &&
          _animateSwipeEnabled) {
        _handleHorizontalSwipeEnd(0, selectedIndex: nextIndex);
        return;
      }
      _clearSwipeState(deferNotifications: inBuild);
      _controller.stop();
      _targetIndex = _currentIndex;
      if (nextIndex == _currentIndex) {
        _switchImmediately(nextIndex, inBuild: inBuild);
        return;
      }
    }
    if (_completingSwipeTarget case final swipeTarget?) {
      // A settling swipe still owns its endpoint, including cancelled swipes.
      applyState(
        () => _pendingIndex = nextIndex == swipeTarget ? null : nextIndex,
      );
      return;
    }
    if (_pendingIndex != null) applyState(() => _pendingIndex = null);
    if (nextIndex == _targetIndex) {
      if (_isAnimating && !_controller.status.isForwardOrCompleted) {
        _controller.forward();
      }
      return;
    }
    UiInteractionCoordinator.instance.beginNavigation(
      _transitionInteraction,
      lockInput: false,
    );
    if (widget.duration == Duration.zero ||
        !TickerMode.getValuesNotifier(context).value.enabled ||
        MediaQuery.disableAnimationsOf(context)) {
      _switchImmediately(nextIndex, inBuild: inBuild);
      return;
    }
    _warmingIndex = null;

    // Skip a superseded target if it has not entered the viewport yet.
    if (_isAnimating && _controller.value == 0 && nextIndex != _currentIndex) {
      _controller.stop();
      _isAnimating = false;
    }

    if (_isAnimating) {
      if (nextIndex == _currentIndex) {
        _controller.reverse().then<void>((_) {
          if (mounted && _controller.status == AnimationStatus.dismissed) {
            _completeTransition(_currentIndex);
          }
        });
        return;
      }
      final direction = nextIndex > _currentIndex ? 1 : -1;
      if (direction == _transitionDirection ||
          !_preparedPages.contains(nextIndex)) {
        // Keep both visible pages moving while preparing a cold destination.
        // A destination on the same side waits for the visible one to settle.
        applyState(() => _pendingIndex = nextIndex);
        return;
      }
      // Swap the visible source when the new destination is on the other side.
      // Re-anchor slide and header animations from their exact current values.
      final slideAnchor = (1.0 - _progress.value).clamp(0.0, 1.0);
      final fadeAnchor = (1.0 - _headerProgress.value).clamp(0.0, 1.0);
      _progress.parent = _controller.drive(
        Tween<double>(
          begin: slideAnchor,
          end: 1.0,
        ).chain(CurveTween(curve: kAppSpringCurve)),
      );
      _headerProgress = _controller.drive(
        Tween<double>(
          begin: fadeAnchor,
          end: 1.0,
        ).chain(CurveTween(curve: kAppSpringCurve)),
      );
      _reverseProgress = ReverseAnimation(_headerProgress);
      applyState(() {
        _currentIndex = _targetIndex;
        _targetIndex = nextIndex;
        _transitionDirection = direction;
      });
      _controller.forward(from: 0);
      return;
    }

    if (nextIndex == _currentIndex) {
      applyState(() {
        _targetIndex = nextIndex;
        _isAnimating = false;
        _controller.value = 1;
      });
      _notifyTransitionCompleted(_currentIndex, deferIfBuilding: inBuild);
      UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
      return;
    }

    applyState(() {
      _targetIndex = nextIndex;
      _transitionDirection = _targetIndex > _currentIndex ? 1 : -1;
      _isAnimating = true;
    });
    _animatePageSwitch();
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _completeTransition(_completingSwipeTarget ?? _targetIndex);
    }
  }

  void _completeTransition(int index) {
    if (!_isAnimating || !mounted) return;
    final pendingIndex = _pendingIndex;
    setState(() {
      _currentIndex = index;
      _targetIndex = index;
      _pendingIndex = null;
      _isAnimating = false;
      _rubberBandOffset.value = Offset.zero;
      _rubberBandStart = 0.0;
      _completingSwipeTarget = null;
      _controller.value = 1;
    });
    if (pendingIndex != null && pendingIndex != index) {
      _syncIndexChanged();
      return;
    }
    _notifyTransitionCompleted(index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isAnimating && !_isDragging) {
        UiInteractionCoordinator.instance.cancelNavigation(
          _transitionInteraction,
        );
        if (mounted) _scheduleIdlePagePreparation();
      }
    });
  }

  Widget _childAt(int index) {
    final visible =
        index == _currentIndex ||
        index == _targetIndex ||
        index == _pendingIndex ||
        index == _warmingIndex;
    if (!visible) {
      return _lazyChildren[index] ?? const SizedBox.shrink();
    }
    // Retain hidden elements, but apply changed query/selection inputs only
    // when they become visible, before their preparation layout.
    if (_dirtyChildren.remove(index)) {
      _lazyChildren[index] = widget.itemBuilder(context, index);
    }
    return _lazyChildren[index] ??= widget.itemBuilder(context, index);
  }

  @override
  void dispose() {
    widget.indexListenable.removeListener(_handleIndexChanged);
    UiInteractionCoordinator.instance.cancelCommit(_pageWarmupKey);
    UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
    _rubberBandOffset.dispose();
    _controller.dispose();
    super.dispose();
  }

  Widget _pageHost({
    required Widget child,
    required bool visible,
    required bool preparing,
    required bool warming,
  }) {
    final interactive =
        visible &&
        !preparing &&
        !_isDragging &&
        !_isAnimating &&
        _pendingIndex == null;
    return _OffstageMediaQueryFreeze(
      offstage: !visible,
      child: _AppPageOffstage(
        offstage: !visible,
        prepareLayout: warming,
        onVisibleLayout: _handleVisiblePageLayout,
        child: TickerMode(
          enabled: interactive,
          child: ExcludeFocus(
            excluding: !interactive,
            child: ExcludeSemantics(
              excluding: !interactive,
              child: IgnorePointer(ignoring: !interactive, child: child),
            ),
          ),
        ),
      ),
    );
  }

  Widget _animatedPage({
    required int index,
    required bool outgoing,
    required bool incoming,
  }) {
    final warming = index == _warmingIndex;
    final preparing =
        index == _pendingIndex &&
        index != _currentIndex &&
        index != _targetIndex &&
        !_preparedPages.contains(index);
    final transitioning =
        (_isDragging || _isAnimating) && _targetIndex != _currentIndex;
    final rubberBanding =
        (_isDragging && _targetIndex == _currentIndex) ||
        (_isAnimating && _rubberBandStart != 0.0);
    final visible =
        preparing ||
        outgoing ||
        incoming ||
        (!transitioning && index == _currentIndex);
    if ((visible || warming) && !_preparedPages.contains(index)) {
      final pageKey = _pageKeys[index];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || index >= _itemCount || _pageKeys[index] != pageKey) {
          return;
        }
        final boundary = pageKey.currentContext?.findRenderObject();
        if (boundary is! RenderBox || !boundary.hasSize) return;
        _preparedPages.add(index);
        if (_warmingIndex == index) {
          setState(() => _warmingIndex = null);
          _scheduleIdlePagePreparation();
        } else if (_isDragging && _targetIndex == index) {
          _handleHorizontalSwipeUpdate(0);
        } else if (_pendingIndex == index) {
          _handleIndexChanged();
        }
      });
    }
    final child = _childAt(index);
    final page = _pageHost(
      child: widget.wrapItem?.call(child, visible || warming) ?? child,
      visible: visible,
      preparing: preparing,
      warming: warming,
    );
    final id = widget.itemIds?[index];
    final key = id == null
        ? ValueKey<String>('app_indexed_page_$index')
        : ValueKey<Object>(id);
    if (widget.duration == Duration.zero) {
      return KeyedSubtree(
        key: key,
        child: RepaintBoundary(key: _pageKeys[index], child: page),
      );
    }
    final animation = preparing
        ? const AlwaysStoppedAnimation<double>(0)
        : outgoing || incoming
        ? _controller
        : const AlwaysStoppedAnimation<double>(1);
    final opacity = preparing
        ? const AlwaysStoppedAnimation<double>(0)
        : outgoing
        ? _reverseProgress
        : incoming
        ? _headerProgress
        : const AlwaysStoppedAnimation<double>(1);
    final directionIndex = _transitionDirection < 0 ? 0 : 1;
    final Animation<Offset> position;
    if (preparing) {
      position = _transitionDirection < 0
          ? const AlwaysStoppedAnimation<Offset>(Offset(-1, 0))
          : const AlwaysStoppedAnimation<Offset>(Offset(1, 0));
    } else if (rubberBanding && index == _currentIndex) {
      position = _isDragging
          ? _rubberBandAnimation
          : _controller.drive(
              Tween<Offset>(
                begin: Offset.zero,
                end: Offset(_rubberBandStart, 0),
              ),
            );
    } else if (incoming) {
      position = _incomingPositions[directionIndex];
    } else if (outgoing) {
      position = _outgoingPositions[directionIndex];
    } else {
      position = const AlwaysStoppedAnimation<Offset>(Offset.zero);
    }
    if (!widget.separateHeader) {
      return KeyedSubtree(
        key: key,
        child: AppSlideTransition(
          position: position,
          child: RepaintBoundary(key: _pageKeys[index], child: page),
        ),
      );
    }
    final parentMotion = context
        .dependOnInheritedWidgetOfExactType<_AppPageMotionScope>();
    final parentHeaderAnimation = parentMotion?.headerAnimation;
    final headerAnimation = parentHeaderAnimation == null
        ? _controller
        : identical(_cachedParentHeaderAnimation, parentHeaderAnimation) &&
              _cachedMergedHeaderAnimation != null
        ? _cachedMergedHeaderAnimation!
        : (_cachedMergedHeaderAnimation = Listenable.merge([
            _controller,
            _cachedParentHeaderAnimation = parentHeaderAnimation,
          ]));
    final pageTransitioning = outgoing || incoming || preparing;
    final parentOpacity = parentMotion?.slidingHeaderOpacity;
    var slidingHeaderOpacity = opacity;
    if (visible && parentOpacity != null) {
      slidingHeaderOpacity = pageTransitioning
          ? _MultiplyAnimation(opacity, parentOpacity)
          : parentOpacity;
    }
    return KeyedSubtree(
      key: key,
      child: _AppPageMotionScope(
        headerAnimation: headerAnimation,
        slidingHeaderOpacity: slidingHeaderOpacity,
        headerViewport: parentMotion?.headerViewport ?? _headerViewport,
        isTransitioning: () =>
            pageTransitioning || (parentMotion?.isTransitioning() ?? false),
        configuration: (
          animation,
          outgoing,
          incoming,
          preparing,
          opacity,
          visible,
          pageTransitioning ? _transitionDirection : 0,
          parentMotion?.configuration,
        ),
        contentBuilder: (context, content) {
          final animated = AppSlideTransition(
            position: position,
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surface,
              child: RepaintBoundary(child: content),
            ),
          );
          // A nested retained stack owns its own switch, while its body still
          // participates when an enclosing navigation stack changes pages.
          return parentMotion?.contentBuilder(context, animated) ?? animated;
        },
        headerBuilder: (context, header) {
          final faded = AppPreparedFadeTransition(
            opacity: opacity,
            child: header,
          );
          return parentMotion?.headerBuilder(context, faded) ?? faded;
        },
        child: RepaintBoundary(key: _pageKeys[index], child: page),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_itemCount == 0) return const SizedBox.shrink();
    final transitioning =
        (_isDragging || _isAnimating) && _targetIndex != _currentIndex;
    final paintOrder = <int>[
      for (var index = 0; index < _itemCount; index++)
        if (index != _currentIndex &&
            index != _targetIndex &&
            index != _pendingIndex &&
            index != _warmingIndex &&
            _lazyChildren[index] != null)
          index,
      _currentIndex,
      if (transitioning) _targetIndex,
      if (_pendingIndex != null &&
          _pendingIndex != _targetIndex &&
          _pendingIndex != _currentIndex)
        _pendingIndex!,
      ?_warmingIndex,
    ];
    final pages = IgnorePointer(
      ignoring: _isDragging || _isAnimating || _pendingIndex != null,
      child: ClipRect(
        key: _headerViewport,
        child: Stack(
          fit: StackFit.expand,
          children: paintOrder
              .map(
                (index) => _animatedPage(
                  index: index,
                  outgoing: transitioning && index == _currentIndex,
                  incoming: transitioning && index == _targetIndex,
                ),
              )
              .toList(growable: false),
        ),
      ),
    );
    final interactivePages = widget.onIndexSelected != null && _itemCount > 1
        ? RawGestureDetector(
            behavior: HitTestBehavior.translucent,
            gestures: <Type, GestureRecognizerFactory>{
              _AppHorizontalPageSwipeRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    _AppHorizontalPageSwipeRecognizer
                  >(
                    () => _AppHorizontalPageSwipeRecognizer(
                      canStart: _canStartHorizontalSwipe,
                      onStart: _handleHorizontalSwipeStart,
                      onUpdate: _handleHorizontalSwipeUpdate,
                      onEnd: _handleHorizontalSwipeEnd,
                      onCancel: _handleHorizontalSwipeCancel,
                    ),
                    (instance) {
                      instance
                        ..canStart = _canStartHorizontalSwipe
                        ..onStart = _handleHorizontalSwipeStart
                        ..onUpdate = _handleHorizontalSwipeUpdate
                        ..onEnd = _handleHorizontalSwipeEnd
                        ..onCancel = _handleHorizontalSwipeCancel;
                    },
                  ),
            },
            child: pages,
          )
        : pages;
    return context
                .findAncestorRenderObjectOfType<_RenderPageTransitionHost>() ==
            null
        ? AppPageTransitionHost(child: interactivePages)
        : interactivePages;
  }

  bool _layoutPrepareScheduled = false;

  void _handleVisiblePageLayout(BoxConstraints constraints) {
    // Hidden pages retain their old layout. After a resize, prepare them at
    // the new size before consuming their visible animation time.
    if (_preparedConstraints != constraints) {
      _preparedConstraints = constraints;
      _preparedPages.removeWhere(
        (index) =>
            index != _currentIndex &&
            index != _targetIndex &&
            index != _pendingIndex,
      );
      if (widget.prepareAdjacentPages && !_layoutPrepareScheduled) {
        _layoutPrepareScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _layoutPrepareScheduled = false;
          if (mounted) _scheduleIdlePagePreparation();
        });
      }
    }
  }
}

class _AppHorizontalPageSwipeRecognizer extends OneSequenceGestureRecognizer {
  _AppHorizontalPageSwipeRecognizer({
    required this.canStart,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
    this.allowLeft = true,
  }) : super(
         supportedDevices: const <PointerDeviceKind>{
           PointerDeviceKind.touch,
           PointerDeviceKind.stylus,
           PointerDeviceKind.invertedStylus,
         },
       );

  bool Function() canStart;
  VoidCallback onStart;
  ValueChanged<double> onUpdate;
  ValueChanged<double> onEnd;
  VoidCallback onCancel;
  bool allowLeft;

  int? _pointer;
  Offset _startPosition = Offset.zero;
  Offset _lastPosition = Offset.zero;
  bool _wonArena = false;
  bool _dragStarted = false;
  double _touchSlop = kTouchSlop;
  VelocityTracker? _velocityTracker;

  bool _allowsDirection(double dx) => dx > 0 || (dx < 0 && allowLeft);

  bool get _hasHorizontalThreshold {
    final total = _lastPosition - _startPosition;
    if (!_allowsDirection(total.dx)) return false;
    final absDx = total.dx.abs();
    final absDy = total.dy.abs();
    return absDx >= _touchSlop * 1.25 && absDx > absDy * 1.5;
  }

  void _beginDrag(double initialDeltaDx) {
    if (_dragStarted || !_wonArena) return;
    if (!canStart()) {
      stopTrackingPointer(_pointer!);
      return;
    }
    _dragStarted = true;
    onStart();
    if (initialDeltaDx != 0.0) {
      onUpdate(initialDeltaDx);
    }
  }

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (!super.isPointerAllowed(event)) return false;
    if (_pointer != null) return false;
    return canStart();
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _startPosition = event.position;
    _lastPosition = event.position;
    _wonArena = false;
    _dragStarted = false;
    _touchSlop = computeHitSlop(event.kind, gestureSettings);
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      _velocityTracker?.addPosition(event.timeStamp, event.position);
      final delta = event.position - _lastPosition;
      _lastPosition = event.position;
      if (_dragStarted) {
        onUpdate(delta.dx);
        return;
      }
      final total = event.position - _startPosition;
      final absDx = total.dx.abs();
      final absDy = total.dy.abs();
      if (absDy >= _touchSlop && absDy >= absDx * 1.15) {
        if (!_wonArena) {
          resolve(GestureDisposition.rejected);
        }
        stopTrackingPointer(event.pointer);
        return;
      }
      if (!_allowsDirection(total.dx)) {
        if (absDx >= _touchSlop && absDx > absDy * 1.5) {
          if (!_wonArena) {
            resolve(GestureDisposition.rejected);
          }
          stopTrackingPointer(event.pointer);
        }
        return;
      }
      // Require slightly more horizontal travel than standard touch slop so
      // child horizontal scrollables and sliders always claim their arena first.
      if (absDx >= _touchSlop * 1.25 && absDx > absDy * 1.5) {
        if (!_wonArena) {
          resolve(GestureDisposition.accepted);
        } else {
          _beginDrag(total.dx);
        }
      }
    } else if (event is PointerUpEvent) {
      final wasStarted = _dragStarted;
      final velocity = wasStarted
          ? (_velocityTracker?.getVelocity().pixelsPerSecond.dx ?? 0.0)
          : 0.0;
      if (!_wonArena) {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(event.pointer);
      if (wasStarted) onEnd(velocity);
    } else if (event is PointerCancelEvent) {
      final wasStarted = _dragStarted;
      if (!_wonArena) {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(event.pointer);
      if (wasStarted) onCancel();
    }
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer != _pointer || _wonArena) return;
    _wonArena = true;
    if (_hasHorizontalThreshold) {
      _beginDrag(_lastPosition.dx - _startPosition.dx);
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer != _pointer) return;
    final wasStarted = _dragStarted;
    stopTrackingPointer(pointer);
    if (wasStarted) onCancel();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointer = null;
    _wonArena = false;
    _dragStarted = false;
    _velocityTracker = null;
  }

  @override
  void dispose() {
    _pointer = null;
    _velocityTracker = null;
    super.dispose();
  }

  @override
  String get debugDescription => 'app horizontal page swipe';
}

class _OffstageMediaQueryFreeze extends StatefulWidget {
  const _OffstageMediaQueryFreeze({
    required this.offstage,
    required this.child,
  });

  final bool offstage;
  final Widget child;

  @override
  State<_OffstageMediaQueryFreeze> createState() =>
      _OffstageMediaQueryFreezeState();
}

class _OffstageMediaQueryFreezeState extends State<_OffstageMediaQueryFreeze> {
  MediaQueryData? _frozenData;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData? effectiveData;
    if (!widget.offstage || _frozenData == null) {
      final live = MediaQuery.maybeOf(context);
      if (live != null) {
        _frozenData = live;
      }
      effectiveData = live;
    } else {
      effectiveData = _frozenData;
    }
    if (effectiveData == null) return widget.child;
    return MediaQuery(data: effectiveData, child: widget.child);
  }
}

class _AppPageOffstage extends Offstage {
  const _AppPageOffstage({
    required super.offstage,
    required this.prepareLayout,
    required this.onVisibleLayout,
    required super.child,
  });

  final bool prepareLayout;
  final ValueChanged<BoxConstraints> onVisibleLayout;

  @override
  RenderOffstage createRenderObject(BuildContext context) =>
      _RenderAppPageOffstage(
        offstage: offstage,
        prepareLayout: prepareLayout,
        onVisibleLayout: onVisibleLayout,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAppPageOffstage renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject
      ..prepareLayout = prepareLayout
      ..onVisibleLayout = onVisibleLayout;
  }
}

class _RenderAppPageOffstage extends RenderOffstage {
  _RenderAppPageOffstage({
    required super.offstage,
    required bool prepareLayout,
    required this.onVisibleLayout,
  }) : _prepareLayout = prepareLayout;

  bool _prepareLayout;
  set prepareLayout(bool value) {
    if (_prepareLayout == value) return;
    _prepareLayout = value;
    if (offstage && value) markNeedsLayout();
  }

  ValueChanged<BoxConstraints> onVisibleLayout;

  @override
  void performLayout() {
    // RenderOffstage normally lays out its child even when hidden. Retain the
    // element tree (scroll, expansion and provider state) without traversing a
    // cached list on each frame or window resize. Activation lays it out using
    // the latest constraints before painting or accepting input.
    if (!offstage) onVisibleLayout(constraints);
    if (!offstage || _prepareLayout) super.performLayout();
  }
}

// Keep the delegate transparent: adding activity wrappers here reparents the
// entire Material route when Flutter installs/removes its received transition.
// The existing page transition observes the real secondary animation instead.
Widget _coveredPageTransition(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  bool allowSnapshotting,
  Widget? child,
) => child!;

/// Reads route identity for event handlers without subscribing their page to
/// isCurrent/canPop changes. Reactive visibility belongs in a local Builder.
ModalRoute<dynamic>? readAppRoute(BuildContext context) {
  final reference = context.getInheritedWidgetOfExactType<_AppRouteReference>();
  // A popup or an unmanaged route in a nested Navigator must not borrow the
  // surrounding Navigator's route. Its normal Flutter lookup remains valid.
  if (reference != null &&
      identical(reference.route.navigator, Navigator.maybeOf(context))) {
    return reference.route;
  }
  return ModalRoute.of(context);
}

class _AppRouteReference extends InheritedWidget {
  const _AppRouteReference({required this.route, required super.child});

  final ModalRoute<dynamic> route;

  @override
  bool updateShouldNotify(_AppRouteReference oldWidget) =>
      route != oldWidget.route;
}

class AppPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPageTransitionsBuilder({this.platform = TargetPlatform.android});

  final TargetPlatform platform;
  AppInteractionEffects get _effects =>
      AppInteractionEffects.forPlatform(platform);

  @override
  DelegatedTransitionBuilder get delegatedTransition => _coveredPageTransition;

  @override
  Duration get transitionDuration => _effects.pagePushDuration;

  @override
  Duration get reverseTransitionDuration => _effects.pagePopDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _CoveringPageTransition(
      contentKey: GlobalObjectKey(route),
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: _AppRouteReference(route: route, child: child),
    );
  }
}

/// Frames ordinary root routes without changing the root Navigator's bounds.
/// Routes with their own transition can paint over the entire window.
class AppRootPageFrame extends InheritedWidget {
  const AppRootPageFrame({
    super.key,
    required this.navigatorKey,
    required this.builder,
    required super.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget Function(BuildContext, Widget) builder;

  static Widget wrap(BuildContext context, Widget page) {
    final frame = context.dependOnInheritedWidgetOfExactType<AppRootPageFrame>();
    if (frame == null ||
        !identical(Navigator.maybeOf(context), frame.navigatorKey.currentState)) {
      return page;
    }
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic> && route.fullscreenDialog) {
      return page;
    }
    return frame.builder(context, page);
  }

  @override
  bool updateShouldNotify(AppRootPageFrame oldWidget) =>
      navigatorKey != oldWidget.navigatorKey || builder != oldWidget.builder;
}

PageRouteBuilder<T> buildAppPageRoute<T>({
  required BuildContext context,
  required Widget child,
  RouteSettings? settings,
  Duration? duration,
  Duration? reverseDuration,
  bool fullscreenDialog = false,
  bool slide = true,
  // Opt in only when the page marks its body with AppPageContentTransition.
  bool separateHeader = false,
}) {
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  final effects = AppInteractionEffects.of(context);
  final effectiveDuration = duration ?? effects.pagePushDuration;
  final effectiveReverseDuration =
      reverseDuration ??
      (duration == null || duration == kAppPagePushDuration
          ? effects.pagePopDuration
          : duration);
  final contentKey = GlobalKey();
  return AppPreparedPageRoute<T>(
    settings: settings,
    fullscreenDialog: fullscreenDialog,
    slide: slide,
    initiallyReducedMotion: reducedMotion,
    transitionDuration: effectiveDuration,
    reverseTransitionDuration: effectiveDuration == Duration.zero
        ? Duration.zero
        : effectiveReverseDuration,
    pageBuilder: (context, animation, secondaryAnimation) => child,
    transitionsBuilder: (context, animation, secondaryAnimation, routedChild) {
      // Instant pages still track their header when another route covers them.
      return _CoveringPageTransition(
        contentKey: contentKey,
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        animatePage: effectiveDuration != Duration.zero,
        slide: slide,
        separateHeader: separateHeader,
        child: routedChild,
      );
    },
  );
}

class BedtimeCanvasRoute extends AppPreparedPageRoute<void> {
  BedtimeCanvasRoute({
    required this.orientation,
    super.initiallyReducedMotion,
    required super.pageBuilder,
    required super.transitionsBuilder,
    required super.transitionDuration,
    required super.reverseTransitionDuration,
    super.settings,
    super.fullscreenDialog,
    super.slide,
  });

  final Orientation orientation;
}

PageRoute<void> buildBedtimeCanvasRoute({
  required BuildContext context,
  required Widget child,
  RouteSettings? settings,
  Duration duration = kAppMotionSlow,
  bool fullscreenDialog = false,
  bool slide = true,
  bool separateHeader = false,
}) {
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  final contentKey = GlobalKey();
  final viewSize = View.of(context).physicalSize;
  return BedtimeCanvasRoute(
    orientation: viewSize.width > viewSize.height
        ? Orientation.landscape
        : Orientation.portrait,
    settings: settings,
    fullscreenDialog: fullscreenDialog,
    slide: slide,
    initiallyReducedMotion: reducedMotion,
    transitionDuration: duration,
    reverseTransitionDuration: duration,
    pageBuilder: (context, animation, secondaryAnimation) => child,
    transitionsBuilder: (context, animation, secondaryAnimation, routedChild) {
      return _CoveringPageTransition(
        contentKey: contentKey,
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        animatePage: duration != Duration.zero,
        slide: slide,
        separateHeader: separateHeader,
        child: routedChild,
      );
    },
  );
}

// Shared route lifecycle: record the first page before consuming entrance time,
// and retain a closing page until its final frame has painted.
class AppPreparedPageRoute<T> extends PageRouteBuilder<T> {
  AppPreparedPageRoute({
    bool initiallyReducedMotion = false,
    required super.pageBuilder,
    required super.transitionsBuilder,
    required super.transitionDuration,
    required super.reverseTransitionDuration,
    super.settings,
    super.fullscreenDialog,
    this.slide = true,
  }) : _reducedMotion = initiallyReducedMotion;

  final bool slide;
  bool _prepared = false;
  bool _disposed = false;
  bool _reducedMotion;
  bool _interactivePopInProgress = false;
  final ValueNotifier<bool> _useLinearSlide = ValueNotifier<bool>(false);
  ValueListenable<bool> get useLinearSlideListenable => _useLinearSlide;
  double? _interactivePopReleaseVelocity;
  NavigatorState? _interactivePopNavigator;
  Timer? _exitCompletionTimer;

  /// Records a gesture release velocity (in viewport-fractions/sec) so the
  /// ensuing reverse transition inherits finger momentum smoothly.
  void setExitReleaseVelocity(double velocityFraction) {
    _interactivePopReleaseVelocity = velocityFraction;
  }

  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) {
    final result = super.canTransitionFrom(previousRoute);
    if (result) {
      final slidesHorizontally = slide && !fullscreenDialog;
      _nonSlidingCoverRoute[previousRoute] = slidesHorizontally ? null : this;
      _slidingCoverRoute[previousRoute] = slidesHorizontally ? this : null;
    }
    return result;
  }

  @override
  Duration get transitionDuration =>
      _reducedMotion ? Duration.zero : super.transitionDuration;

  @override
  Duration get reverseTransitionDuration =>
      _reducedMotion ? Duration.zero : super.reverseTransitionDuration;

  // Match the theme delegate without introducing a second activity subtree.
  @override
  DelegatedTransitionBuilder get delegatedTransition => _coveredPageTransition;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    if (_reducedMotion != reducedMotion) {
      _reducedMotion = reducedMotion;
      controller!.duration = transitionDuration;
      controller!.reverseDuration = reverseTransitionDuration;
      if (reducedMotion) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_disposed || !_reducedMotion) return;
          switch (controller!.status) {
            case AnimationStatus.forward:
              controller!.value = 1;
            case AnimationStatus.reverse:
              controller!.value = 0;
            case AnimationStatus.completed:
            case AnimationStatus.dismissed:
              break;
          }
        });
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isActive) _prepared = true;
    });
    final page = super.buildPage(context, animation, secondaryAnimation);
    final supportsEdgeSwipe =
        defaultTargetPlatform != TargetPlatform.windows &&
        !fullscreenDialog &&
        !isFirst;
    return _AppRouteReference(
      route: this,
      child: supportsEdgeSwipe
          ? _EdgeSwipeBackLayer(
              route: this,
              enabled: !reducedMotion,
              child: page,
            )
          : page,
    );
  }

  @override
  Simulation? createSimulation({required bool forward}) {
    if (!forward &&
        reverseTransitionDuration != Duration.zero &&
        controller!.value > 0) {
      void scheduleExitCompletion() {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_disposed) return;
          // Finalize after the offscreen frame has painted, outside the
          // animation callback that delivered its final position.
          _exitCompletionTimer = Timer(Duration.zero, () {
            if (!_disposed) controller!.value = 0;
          });
        });
      }

      if (_useLinearSlide.value || _interactivePopReleaseVelocity != null) {
        final releaseVelocity = _interactivePopReleaseVelocity ?? 0.0;
        _interactivePopReleaseVelocity = null;
        return _PostFrameInteractiveExitSimulation(
          initialValue: controller!.value,
          initialVelocity: (-releaseVelocity).clamp(-8.0, 0.0),
          onFinished: scheduleExitCompletion,
        );
      }
      return _PostFrameExitSimulation(
        initialValue: controller!.value,
        duration: reverseTransitionDuration,
        onFinished: scheduleExitCompletion,
      );
    }
    if (!forward || _prepared || transitionDuration == Duration.zero) {
      return null;
    }
    return _PreparedPageSimulation(
      duration: transitionDuration,
      isPrepared: () => _prepared,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _exitCompletionTimer?.cancel();
    _useLinearSlide.dispose();
    final nav = _interactivePopNavigator ?? navigator;
    final hadInteractivePop = _interactivePopInProgress;
    _interactivePopInProgress = false;
    _interactivePopNavigator = null;
    if (hadInteractivePop &&
        nav != null &&
        nav.mounted &&
        nav.userGestureInProgress) {
      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (nav.mounted && nav.userGestureInProgress) {
            nav.didStopUserGesture();
          }
        });
      } else {
        nav.didStopUserGesture();
      }
    }
    super.dispose();
  }

  bool get _canStartInteractivePop =>
      !_disposed &&
      isCurrent &&
      !fullscreenDialog &&
      !isFirst &&
      popDisposition == RoutePopDisposition.pop &&
      navigator != null;

  bool _startInteractivePop() {
    if (!_canStartInteractivePop || _interactivePopInProgress) return false;
    final nav = navigator!;
    controller?.stop();
    _interactivePopReleaseVelocity = null;
    _useLinearSlide.value = true;
    nav.didStartUserGesture();
    _interactivePopInProgress = true;
    _interactivePopNavigator = nav;
    return true;
  }

  double? _setInteractivePopValue(double value) {
    if (_disposed || controller == null) return null;
    final next = value.clamp(0.0, 1.0);
    controller!.value = next;
    return next;
  }

  double? _updateInteractivePop(double deltaFraction) {
    if (_disposed || controller == null) return null;
    return _setInteractivePopValue(controller!.value - deltaFraction);
  }

  void _endInteractivePop(double velocityFraction, {bool cancelled = false}) {
    final nav = navigator ?? _interactivePopNavigator;
    final hadInteractivePop = _interactivePopInProgress;
    _interactivePopInProgress = false;
    _interactivePopNavigator = null;

    void finish() {
      if (!_disposed && controller != null && nav != null) {
        if (!cancelled &&
            (velocityFraction >= 0.65 ||
                (controller!.value <= 0.68 && velocityFraction > -0.5))) {
          if (isCurrent) {
            _interactivePopReleaseVelocity = velocityFraction;
            nav.pop();
          }
        } else if (isActive) {
          if (_reducedMotion ||
              (controller!.value >= 1.0 && velocityFraction <= 0)) {
            controller!.value = 1.0;
            _useLinearSlide.value = false;
          } else {
            final spring = SpringDescription.withDampingRatio(
              mass: 1.0,
              stiffness: 720.0,
            );
            final simulation = _PageSwipeSpringSimulation(
              spring,
              controller!.value,
              1.0,
              (-velocityFraction).clamp(-6.0, 6.0),
            );
            controller!.animateWith(simulation).whenCompleteOrCancel(() {
              if (!_disposed && !_interactivePopInProgress) {
                if (controller != null && controller!.value >= 0.995) {
                  controller!.value = 1.0;
                }
                if (controller?.status == AnimationStatus.completed) {
                  _useLinearSlide.value = false;
                }
              }
            });
          }
        } else {
          _useLinearSlide.value = false;
        }
      }
      if (hadInteractivePop &&
          nav != null &&
          nav.mounted &&
          nav.userGestureInProgress) {
        nav.didStopUserGesture();
      }
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => finish());
      return;
    }
    finish();
  }
}

class _EdgeSwipeBackLayer extends StatefulWidget {
  const _EdgeSwipeBackLayer({
    required this.route,
    this.enabled = true,
    required this.child,
  });

  final AppPreparedPageRoute<dynamic> route;
  final bool enabled;
  final Widget child;

  @override
  State<_EdgeSwipeBackLayer> createState() => _EdgeSwipeBackLayerState();
}

class _EdgeSwipeBackLayerState extends State<_EdgeSwipeBackLayer>
    with WidgetsBindingObserver {
  static const double _edgeWidth = 48;
  bool _dragging = false;
  bool _predictiveBackActive = false;
  bool _thresholdHapticTriggered = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant _EdgeSwipeBackLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((_dragging || _predictiveBackActive) &&
        ((oldWidget.enabled && !widget.enabled) ||
            !identical(oldWidget.route, widget.route))) {
      _dragging = false;
      _predictiveBackActive = false;
      _thresholdHapticTriggered = false;
      oldWidget.route._endInteractivePop(0.0, cancelled: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_dragging || _predictiveBackActive) {
      _dragging = false;
      _predictiveBackActive = false;
      _thresholdHapticTriggered = false;
      widget.route._endInteractivePop(0.0, cancelled: true);
    }
    super.dispose();
  }

  void _checkThresholdHaptic(double value) {
    if (!_thresholdHapticTriggered && value <= 0.68) {
      _thresholdHapticTriggered = true;
      unawaited(
        AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
      );
    } else if (_thresholdHapticTriggered && value > 0.72) {
      _thresholdHapticTriggered = false;
    }
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (!mounted ||
        !widget.enabled ||
        !widget.route.slide ||
        _dragging ||
        _predictiveBackActive ||
        !TickerMode.valuesOf(context).enabled ||
        !widget.route._canStartInteractivePop) {
      return false;
    }
    _predictiveBackActive = widget.route._startInteractivePop();
    _thresholdHapticTriggered = false;
    if (_predictiveBackActive) {
      final value = widget.route._setInteractivePopValue(
        1.0 - backEvent.progress,
      );
      if (value != null) _checkThresholdHaptic(value);
    }
    return _predictiveBackActive;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_predictiveBackActive) return;
    final value = widget.route._setInteractivePopValue(
      1.0 - backEvent.progress,
    );
    if (value != null) _checkThresholdHaptic(value);
  }

  @override
  void handleCommitBackGesture() {
    if (!_predictiveBackActive) return;
    _predictiveBackActive = false;
    _thresholdHapticTriggered = false;
    widget.route._endInteractivePop(1.2);
  }

  @override
  void handleCancelBackGesture() {
    if (!_predictiveBackActive) return;
    _predictiveBackActive = false;
    _thresholdHapticTriggered = false;
    widget.route._endInteractivePop(0.0, cancelled: true);
  }

  void _handleDragStart() {
    if (_predictiveBackActive) return;
    _dragging = widget.route._startInteractivePop();
    _thresholdHapticTriggered = false;
  }

  void _handleDragUpdate(double delta) {
    if (!_dragging) return;
    final width = context.size?.width ?? 0;
    if (width <= 0) return;
    final value = widget.route._updateInteractivePop(delta / width);
    if (value != null) _checkThresholdHaptic(value);
  }

  void _handleDragEnd(double pixelsPerSecond) {
    if (!_dragging) return;
    _dragging = false;
    _thresholdHapticTriggered = false;
    final width = context.size?.width ?? 0;
    final velocity = width > 0 ? pixelsPerSecond / width : 0.0;
    widget.route._endInteractivePop(velocity);
  }

  void _handleDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _thresholdHapticTriggered = false;
    widget.route._endInteractivePop(0.0, cancelled: true);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (widget.enabled)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: _edgeWidth,
            child: RawGestureDetector(
              behavior: HitTestBehavior.translucent,
              gestures: {
                _AppHorizontalPageSwipeRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      _AppHorizontalPageSwipeRecognizer
                    >(
                      () => _AppHorizontalPageSwipeRecognizer(
                        canStart: () => widget.route._canStartInteractivePop,
                        onStart: _handleDragStart,
                        onUpdate: _handleDragUpdate,
                        onEnd: _handleDragEnd,
                        onCancel: _handleDragCancel,
                        allowLeft: false,
                      ),
                      (instance) {
                        instance.canStart = () =>
                            widget.route._canStartInteractivePop;
                        instance.onStart = _handleDragStart;
                        instance.onUpdate = _handleDragUpdate;
                        instance.onEnd = _handleDragEnd;
                        instance.onCancel = _handleDragCancel;
                        instance.allowLeft = false;
                      },
                    ),
              },
            ),
          ),
      ],
    );
  }
}

class _PostFrameInteractiveExitSimulation extends Simulation {
  _PostFrameInteractiveExitSimulation({
    required double initialValue,
    required double initialVelocity,
    required this.onFinished,
  }) : _spring = SpringSimulation(
         SpringDescription.withDampingRatio(mass: 1.0, stiffness: 720.0),
         initialValue,
         0.0,
         initialVelocity,
         tolerance: const Tolerance(distance: 0.004, velocity: 0.02),
       );

  final SpringSimulation _spring;
  final VoidCallback onFinished;
  bool _completionScheduled = false;

  @override
  double x(double time) {
    final value = _spring.x(time);
    if (_spring.isDone(time) || value <= 0.004) {
      if (!_completionScheduled) {
        _completionScheduled = true;
        onFinished();
      }
      return 0.0;
    }
    return value.clamp(0.0, 1.0);
  }

  @override
  double dx(double time) => _spring.isDone(time) ? 0.0 : _spring.dx(time);

  @override
  bool isDone(double time) => false;
}

class _PostFrameExitSimulation extends Simulation {
  _PostFrameExitSimulation({
    required this.initialValue,
    required Duration duration,
    required this.onFinished,
  }) : _duration =
           duration.inMicroseconds /
           Duration.microsecondsPerSecond *
           initialValue;

  final double initialValue;
  final double _duration;
  final VoidCallback onFinished;
  bool _completionScheduled = false;

  @override
  double x(double time) {
    if (time >= _duration) {
      if (!_completionScheduled) {
        _completionScheduled = true;
        onFinished();
      }
      return 0;
    }
    return initialValue * (1 - time / _duration);
  }

  @override
  double dx(double time) => _duration == 0 ? 0 : -initialValue / _duration;

  @override
  bool isDone(double time) => false;
}

class _PageSwipeSpringSimulation extends SpringSimulation {
  _PageSwipeSpringSimulation(
    SpringDescription spring,
    double start,
    this.target,
    double velocity,
  ) : super(
        spring,
        start,
        target,
        velocity,
        tolerance: const Tolerance(velocity: 0.01),
      );

  final double target;

  @override
  bool isDone(double time) {
    // The controller clamps to the endpoint even when the spring overshoots.
    // Finish on that frame so the stationary page can accept input.
    final position = super.x(time);
    return (target == 1 ? position >= target : position <= target) ||
        super.isDone(time);
  }
}

// Keep one continuous TickerFuture/status sequence while the first page frame
// lays out. A long preparation frame does not consume the visible animation.
class _PreparedPageSimulation extends Simulation {
  _PreparedPageSimulation({
    required Duration duration,
    required this.isPrepared,
  }) : _durationUs = duration.inMicroseconds;

  final int _durationUs;
  final bool Function() isPrepared;
  int? _visibleStartUs;

  // Restore the ticker's microsecond precision before subtracting timestamps.
  int _elapsedUs(double time) {
    final nowUs = (time * Duration.microsecondsPerSecond).round();
    _visibleStartUs ??= nowUs;
    return nowUs - _visibleStartUs!;
  }

  @override
  double x(double time) {
    if (!isPrepared()) {
      return 0;
    }
    // Anchor to the first prepared tick, not the preceding vsync: that gap
    // includes the actual first layout cost, which must not skip the entrance.
    return (_elapsedUs(time) / _durationUs).clamp(0.0, 1.0);
  }

  @override
  double dx(double time) =>
      isPrepared() ? Duration.microsecondsPerSecond / _durationUs : 0;

  @override
  bool isDone(double time) =>
      _visibleStartUs != null && _elapsedUs(time) >= _durationUs;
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

/// Telegram-style single-frame screenshot circular reveal host for theme changes.
///
/// Captures the pre-change frame into a GPU texture, lets the underlying app
/// switch theme in 1 frame (`AnimationStyle.noAnimation`), and animates an
/// expanding circular cutout through the old snapshot from the tap origin.
class AppThemeRevealHost extends StatefulWidget {
  const AppThemeRevealHost({super.key, required this.child});

  final Widget child;

  static Future<T> run<T>({
    required BuildContext context,
    required Future<T> Function() applyChange,
    Offset? globalOrigin,
  }) {
    final host = context.findAncestorStateOfType<_AppThemeRevealHostState>();
    if (host == null) return applyChange();
    final resolvedOrigin = globalOrigin ?? _centerGlobalOffsetOf(context);
    return host._captureAndRun<T>(
      applyChange: applyChange,
      globalOrigin: resolvedOrigin,
    );
  }

  static Offset? _centerGlobalOffsetOf(BuildContext context) {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;
    return renderObject.localToGlobal(renderObject.size.center(Offset.zero));
  }

  @override
  State<AppThemeRevealHost> createState() => _AppThemeRevealHostState();
}

class _AppThemeRevealHostState extends State<AppThemeRevealHost>
    with SingleTickerProviderStateMixin {
  static const Duration _revealDuration = Duration(milliseconds: 380);
  static const Curve _revealCurve = Cubic(0.22, 0.61, 0.36, 1.0);

  final GlobalKey _boundaryKey = GlobalKey();
  late final AnimationController _controller;
  late final CurvedAnimation _progress;
  ui.Image? _snapshot;
  Offset _localOrigin = Offset.zero;
  bool _snapshotNativeScale = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _revealDuration)
      ..addStatusListener(_handleStatus);
    _progress = CurvedAnimation(parent: _controller, curve: _revealCurve);
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _disposeSnapshot();
      if (mounted) setState(() {});
    }
  }

  void _disposeSnapshot() {
    _snapshot?.dispose();
    _snapshot = null;
  }

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    _disposeSnapshot();
    super.dispose();
  }

  Future<T> _captureAndRun<T>({
    required Future<T> Function() applyChange,
    Offset? globalOrigin,
  }) async {
    if (!mounted ||
        !AppInteractionEffects.of(context).animateThemeReveal ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        !TickerMode.valuesOf(context).enabled) {
      return applyChange();
    }
    final boundary =
        _boundaryKey.currentContext?.findRenderObject()
            as _RenderThemeCaptureBoundary?;
    ui.Image? captured;
    Offset localOrigin = Offset.zero;
    if (boundary != null &&
        boundary.attached &&
        boundary.hasSize &&
        !boundary.size.isEmpty) {
      try {
        final dpr = View.maybeOf(context)?.devicePixelRatio ?? 1.0;
        // Support modern tall displays (e.g. 1080x2400) at native DPR without blur.
        final size = boundary.size;
        final pixelLimit = math.sqrt(1440 * 3200 / (size.width * size.height));
        final captureRatio = math.min(dpr.clamp(1.0, 3.0), pixelLimit);
        _snapshotNativeScale = (captureRatio - dpr).abs() < 0.02;
        captured = boundary.captureLastPaintedImage(
          pixelRatio: captureRatio,
        );
        localOrigin = globalOrigin != null
            ? boundary.globalToLocal(globalOrigin)
            : boundary.size.center(Offset.zero);
      } catch (_) {
        captured?.dispose();
        captured = null;
      }
    }
    if (captured == null) {
      return applyChange();
    }

    _disposeSnapshot();
    _controller.reset();
    setState(() {
      _snapshot = captured;
      _localOrigin = localOrigin;
    });
    final future = applyChange();
    if (mounted && _snapshot != null) {
      unawaited(_controller.forward());
    }
    return future;
  }

  @override
  Widget build(BuildContext context) {
    if (!AppInteractionEffects.of(context).animateThemeReveal) {
      return widget.child;
    }
    final snapshot = _snapshot;
    return Stack(
      fit: StackFit.expand,
      children: [
        _ThemeCaptureBoundary(key: _boundaryKey, child: widget.child),
        if (snapshot != null)
          Positioned.fill(
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: CustomPaint(
                    key: const ValueKey<String>('app_theme_circular_reveal'),
                    painter: _ThemeCircularRevealPainter(
                      snapshot: snapshot,
                      origin: _localOrigin,
                      progress: _progress,
                      nativeScale: _snapshotNativeScale,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ThemeCaptureBoundary extends SingleChildRenderObjectWidget {
  const _ThemeCaptureBoundary({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderThemeCaptureBoundary();
}

class _RenderThemeCaptureBoundary extends RenderProxyBox {
  @override
  bool get isRepaintBoundary => true;

  /// Captures the most recently composited GPU layer even when a tap gesture's
  /// ink highlight has already marked a descendant dirty before [onTap] runs.
  ui.Image? captureLastPaintedImage({required double pixelRatio}) {
    final currentLayer = layer;
    if (currentLayer is! OffsetLayer || !hasSize || size.isEmpty) return null;
    return currentLayer.toImageSync(Offset.zero & size, pixelRatio: pixelRatio);
  }
}

class _ThemeCircularRevealPainter extends CustomPainter {
  _ThemeCircularRevealPainter({
    required this.snapshot,
    required this.origin,
    required this.progress,
    this.nativeScale = false,
  }) : super(repaint: progress);

  final ui.Image snapshot;
  final Offset origin;
  final Animation<double> progress;
  final bool nativeScale;

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value.clamp(0.0, 1.0);
    if (t >= 1.0 || size.isEmpty) return;

    final maxDx = math.max(origin.dx, size.width - origin.dx);
    final maxDy = math.max(origin.dy, size.height - origin.dy);
    final maxRadius = math.sqrt(maxDx * maxDx + maxDy * maxDy);
    final radius = maxRadius * t;

    final dstRect = Offset.zero & size;
    final srcRect = Rect.fromLTWH(
      0,
      0,
      snapshot.width.toDouble(),
      snapshot.height.toDouble(),
    );

    canvas.save();
    if (radius > 0.5) {
      final clipPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(dstRect)
        ..addOval(Rect.fromCircle(center: origin, radius: radius));
      canvas.clipPath(clipPath);
    }
    canvas.drawImageRect(
      snapshot,
      srcRect,
      dstRect,
      Paint()
        ..filterQuality = nativeScale
            ? FilterQuality.none
            : FilterQuality.medium,
    );
    canvas.restore();

    if (radius > 2.0 && t < 0.98) {
      final ringPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..isAntiAlias = true
        ..color = Colors.white.withValues(alpha: 0.14 * (1.0 - t));
      canvas.drawCircle(origin, radius, ringPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ThemeCircularRevealPainter oldDelegate) {
    return !identical(oldDelegate.snapshot, snapshot) ||
        oldDelegate.origin != origin ||
        oldDelegate.progress != progress;
  }
}

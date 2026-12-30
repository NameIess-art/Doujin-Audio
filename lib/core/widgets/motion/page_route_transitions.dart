part of '../app_transitions.dart';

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

class _AppPageHeaderScope extends InheritedWidget {
  const _AppPageHeaderScope({required super.child});

  @override
  bool updateShouldNotify(_AppPageHeaderScope oldWidget) => false;
}

class AppPageHeaderTransition extends StatelessWidget {
  const AppPageHeaderTransition({super.key, required this.child});
  final Widget child;

  static bool isInHeaderOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AppPageHeaderScope>() != null;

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
    final hitRegion = _AppPageHeaderScope(
      child: Listener(behavior: HitTestBehavior.opaque, child: child),
    );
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

/// Binary step opacity animation for classic rectangular headers.
///
/// Emits only `0.0` or `1.0` so classic title bars switch content directly
/// during route or tab transitions without fading the bar surface or controls.
class _ClassicHeaderStepAnimation extends Animation<double>
    with
        AnimationLazyListenerMixin,
        AnimationLocalListenersMixin,
        AnimationLocalStatusListenersMixin {
  _ClassicHeaderStepAnimation({
    required this.parent,
    required double Function() evaluate,
    this.listenable,
  }) : _evaluate = evaluate;

  final Animation<double> parent;
  final double Function() _evaluate;
  final Listenable? listenable;
  double? _lastNotifiedValue;

  @override
  AnimationStatus get status => parent.status;

  @override
  double get value => _evaluate();

  void _handleChanged() {
    final next = _evaluate();
    if (_lastNotifiedValue == next) return;
    _lastNotifiedValue = next;
    notifyListeners();
  }

  void _handleStatusChanged(AnimationStatus status) {
    _handleChanged();
    notifyStatusListeners(status);
  }

  @override
  void didStartListening() {
    _lastNotifiedValue = _evaluate();
    parent.addListener(_handleChanged);
    parent.addStatusListener(_handleStatusChanged);
    listenable?.addListener(_handleChanged);
  }

  @override
  void didStopListening() {
    parent.removeListener(_handleChanged);
    parent.removeStatusListener(_handleStatusChanged);
    listenable?.removeListener(_handleChanged);
    _lastNotifiedValue = null;
  }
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
  late Animation<double> _classicPrimaryOpacity;
  late Animation<double> _classicCoveredOpacity;
  late Animation<double> _classicCombinedHeaderOpacity;
  late Listenable _headerAnimation;
  Animation<double>? _routeSecondaryAnimation;
  ModalRoute<dynamic>? _trackedRoute;
  AppPreparedPageRoute<dynamic>? _trackedPreparedRoute;
  AppPreparedPageRoute<dynamic>? _trackedSlidingCoverRoute;
  bool _disableAnimations = false;
  bool _isClassicBarStyle = false;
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
      _handleSecondaryLinearSlideChanged,
    );
    _trackedSlidingCoverRoute = activeCover;
    activeCover?._useLinearSlide.addListener(
      _handleSecondaryLinearSlideChanged,
    );
  }

  void _handleLinearSlideChanged() {
    _syncSlideProgress();
    _headerStatusTick.value++;
  }

  void _handleSecondaryLinearSlideChanged() {
    _syncSecondarySlideProgress();
    _headerStatusTick.value++;
  }

  static double _evaluateClassicRouteStep(
    Animation<double> animation, {
    required bool invert,
    required bool interactiveDrag,
  }) {
    final value = animation.value;
    final bool active;
    if (interactiveDrag) {
      active = value >= 0.5;
    } else {
      switch (animation.status) {
        case AnimationStatus.completed:
          active = true;
        case AnimationStatus.dismissed:
          active = false;
        case AnimationStatus.forward:
          active = value > 0.0;
        case AnimationStatus.reverse:
          active = false;
      }
    }
    return (active != invert) ? 1.0 : 0.0;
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
    _classicPrimaryOpacity = _ClassicHeaderStepAnimation(
      parent: widget.animation,
      listenable: _headerStatusTick,
      evaluate: () => _evaluateClassicRouteStep(
        widget.animation,
        invert: false,
        interactiveDrag: _useLinearSlide,
      ),
    );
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
    _classicCoveredOpacity = _ClassicHeaderStepAnimation(
      parent: _secondaryAnimation,
      listenable: _headerStatusTick,
      evaluate: () => _evaluateClassicRouteStep(
        _secondaryAnimation,
        invert: true,
        interactiveDrag: _useLinearSecondarySlide,
      ),
    );
    _classicCombinedHeaderOpacity = _MultiplyAnimation(
      _classicPrimaryOpacity,
      _classicCoveredOpacity,
    );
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
      _trackedPreparedRoute?._useLinearSlide.removeListener(
        _handleLinearSlideChanged,
      );
      _trackedPreparedRoute = preparedRoute;
      preparedRoute?._useLinearSlide.addListener(_handleLinearSlideChanged);
    }
    _syncSlideProgress();
    _syncSecondarySlideProgress();

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final disableChanged = _disableAnimations != disableAnimations;
    _disableAnimations = disableAnimations;

    final isClassic = AppDesignTokens.of(context).isClassicHeaderBarStyle;
    final classicChanged = _isClassicBarStyle != isClassic;
    _isClassicBarStyle = isClassic;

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
    if (secondaryChanged || disableChanged || classicChanged) {
      _updateHeaderAnimation();
      _transition = null;
    }
  }

  @override
  void dispose() {
    _trackedSlidingCoverRoute?._useLinearSlide.removeListener(
      _handleSecondaryLinearSlideChanged,
    );
    _trackedSlidingCoverRoute = null;
    _trackedPreparedRoute?._useLinearSlide.removeListener(
      _handleLinearSlideChanged,
    );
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
    final isClassic = _isClassicBarStyle;
    final headerCoveredOpacity = isClassic
        ? _classicCoveredOpacity
        : _coveredOpacity;
    final headerCombinedOpacity = isClassic
        ? _classicCombinedHeaderOpacity
        : _combinedHeaderOpacity;
    final page = _AppPageMotionScope(
      key: widget.contentKey,
      headerAnimation: _headerAnimation,
      slidingHeaderOpacity:
          animatePage && (widget.slide || (isClassic && widget.separateHeader))
          ? headerCombinedOpacity
          : headerCoveredOpacity,
      headerViewport: _headerViewport,
      isTransitioning: _isHeaderTransitioning,
      configuration: (
        widget.animation,
        _secondaryAnimation,
        constraints.maxWidth,
        animatePage,
        widget.slide,
        widget.separateHeader,
        isClassic,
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
            opacity: headerCoveredOpacity,
            child: boundaryHeader,
          );
        } else {
          fadedHeader = AppPreparedFadeTransition(
            opacity: headerCombinedOpacity,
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
      final skipAnimation =
          MediaQuery.disableAnimationsOf(context) ||
          AppDesignTokens.of(context).isClassicHeaderBarStyle;
      if (!skipAnimation && box != null && box.hasSize) {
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
    final isClassic = AppDesignTokens.of(context).isClassicHeaderBarStyle;
    final duration = (MediaQuery.disableAnimationsOf(context) || isClassic)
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
        if (widget.showBackground &&
            !AppDesignTokens.of(context).isClassicHeaderBarStyle)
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

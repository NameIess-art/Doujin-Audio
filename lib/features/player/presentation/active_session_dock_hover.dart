part of 'active_session_carousel.dart';

class _DockHover extends StatefulWidget {
  const _DockHover({
    required this.sessions,
    required this.index,
    required this.child,
  });

  final List<PlaybackSessionSnapshot> sessions;
  final ValueListenable<int> index;
  final Widget child;

  @override
  State<_DockHover> createState() => _DockHoverState();
}

class _DockHoverState extends State<_DockHover>
    with SingleTickerProviderStateMixin {
  static const _enterDelay = Duration(milliseconds: 180);
  static const _leaveDelay = Duration(milliseconds: 280);

  final _portal = OverlayPortalController();
  final _link = LayerLink();
  final _cardFocusNode = FocusNode(canRequestFocus: false);
  final _controlsFocusNode = FocusNode(canRequestFocus: false);
  late final _animation = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.dismissed) {
        HardwareKeyboard.instance.removeHandler(_handleKey);
        _setPortalOpenCount(false);
        _portal.hide();
      }
    });
  late final _sizeAnimation = CurvedAnimation(
    parent: _animation,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  Timer? _delay;
  bool _overCard = false;
  bool _overControls = false;
  bool _cardFocused = false;
  bool _controlsFocused = false;
  bool _seeking = false;
  bool _dismissedByEscape = false;
  bool _suppressReopenOnCardFocus = false;
  bool _countedOpen = false;

  bool get _hasFocus => _cardFocused || _controlsFocused;

  @override
  void initState() {
    super.initState();
    AppTransientOverlayState.openMenuCount.addListener(_handleMenuCountChanged);
  }

  void _setPortalOpenCount(bool open) {
    if (_countedOpen == open) return;
    _countedOpen = open;
    final current = AppTransientOverlayState.openDockPanelCount.value;
    AppTransientOverlayState.openDockPanelCount.value = open
        ? current + 1
        : (current > 0 ? current - 1 : 0);
  }

  void _handleMenuCountChanged() {
    if (!mounted) return;
    if (AppTransientOverlayState.hasOpenMenu) {
      if (_portal.isShowing) _delay?.cancel();
      return;
    }
    _update();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final effects = AppInteractionEffects.of(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    _animation.duration = reduced
        ? Duration.zero
        : effects.overlayEnterDuration;
    _animation.reverseDuration = reduced
        ? Duration.zero
        : effects.overlayExitDuration;
    _sizeAnimation
      ..curve = effects.overlayCurve
      ..reverseCurve = effects.overlayReverseCurve;
    if (!TickerMode.valuesOf(context).enabled) _delay?.cancel();
  }

  void _update() {
    _delay?.cancel();
    final keepOpen =
        _overControls ||
        _controlsFocused ||
        ((_overCard || _cardFocused) && !_dismissedByEscape) ||
        (_portal.isShowing && AppTransientOverlayState.hasOpenMenu);
    if (keepOpen) {
      if (_portal.isShowing) {
        _animation.forward();
      } else {
        _delay = Timer(_enterDelay, () {
          if (!mounted || !TickerMode.valuesOf(context).enabled) return;
          if (!_overControls &&
              !_controlsFocused &&
              ((!_overCard && !_cardFocused) || _dismissedByEscape)) {
            return;
          }
          _portal.show();
          _setPortalOpenCount(true);
          HardwareKeyboard.instance.addHandler(_handleKey);
          _animation.forward();
        });
      }
    } else if (!_seeking && _portal.isShowing) {
      _delay = Timer(_leaveDelay, _close);
    }
  }

  bool _hasModalAbove() {
    if (AppTransientOverlayState.hasOpenMenu) return true;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext != null) {
      final focusRoute = ModalRoute.of(focusContext);
      if (focusRoute != null && focusRoute is! PageRoute<dynamic>) {
        return true;
      }
    }
    final route = ModalRoute.of(context);
    if (route?.isCurrent == false) return true;
    return false;
  }

  void _restoreCardFocus() {
    final target = _cardFocusNode.traversalDescendants.firstWhere(
      (node) => node.canRequestFocus,
      orElse: () => _cardFocusNode,
    );
    if (target.canRequestFocus) {
      target.requestFocus();
    }
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted ||
        !_portal.isShowing ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        _seeking ||
        _hasModalAbove()) {
      return false;
    }
    final restoreFocus = _controlsFocused || _controlsFocusNode.hasFocus;
    _dismissedByEscape = _overCard || _cardFocused || restoreFocus;
    if (restoreFocus) _suppressReopenOnCardFocus = true;
    _close();
    if (restoreFocus) _restoreCardFocus();
    return true;
  }

  void _close() {
    _delay?.cancel();
    _overControls = false;
    _controlsFocused = false;
    if (!mounted) return;
    _animation.reverse();
  }

  void _endSeek() {
    _seeking = false;
    if (!mounted) return;
    if (!_overCard && !_overControls && !_hasFocus) _update();
  }

  @override
  void dispose() {
    _delay?.cancel();
    AppTransientOverlayState.openMenuCount.removeListener(
      _handleMenuCountChanged,
    );
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _setPortalOpenCount(false);
    _cardFocusNode.dispose();
    _controlsFocusNode.dispose();
    _sizeAnimation.dispose();
    _animation.dispose();
    super.dispose();
  }

  Widget _buildControls() => ValueListenableBuilder<int>(
    valueListenable: widget.index,
    builder: (context, index, _) {
      final snapshot = widget.sessions[index % widget.sessions.length];
      return Consumer(
        builder: (context, ref, _) {
          final session =
              ref.watch(playbackSessionProvider(snapshot.id)) ?? snapshot;
          final playback = ref.read(playbackFacadeProvider);
          final theme = Theme.of(context);
          final cs = theme.colorScheme;
          final queueColor = session.playbackQueue?.colorValue;
          final effectiveTheme = queueColor == null
              ? theme
              : () {
                  final accent = appReadableAccentColor(
                    Color(queueColor),
                    cs.surfaceContainerHigh,
                  );
                  return theme.copyWith(
                    colorScheme: cs.copyWith(
                      primary: accent,
                      onPrimary: appReadableOnColor(accent),
                    ),
                  );
                }();
          return Theme(
            data: effectiveTheme,
            child: Material(
              type: MaterialType.transparency,
              child: Row(
                children: [
                  Expanded(
                    child: SessionProgressBar(
                      session: session,
                      playback: playback,
                      tooltipOnly: true,
                      onSeekStart: () {
                        _seeking = true;
                        _delay?.cancel();
                      },
                      onSeekCancel: _endSeek,
                      onManualSeek: (_) => _endSeek(),
                    ),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 112,
                    child: PrimaryPlaybackControls(
                      session: session,
                      playback: playback,
                      isLandscape: true,
                      compactLandscape: true,
                      dock: true,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final narrow = width < _expandedDockThreshold;
        const height = kActiveSessionCarouselDockHeight;
        const corner = height / 2;
        final radius = BorderRadius.circular(corner);
        return OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (overlayContext) {
            final viewport = MediaQuery.sizeOf(overlayContext).width;
            final box =
                _cardFocusNode.context?.findRenderObject() as RenderBox?;
            final x = box?.localToGlobal(Offset.zero).dx ?? 0;
            final expandSide =
                narrow && (viewport - x - width >= 228 || x >= 228);
            final expandLeft = expandSide && viewport - x - width < 228;
            final expandedWidth =
                (expandSide ? width + 228 : width.clamp(240.0, double.infinity))
                    .clamp(0.0, viewport);
            final shift = expandLeft
                ? width - expandedWidth
                : x.clamp(0.0, viewport - expandedWidth) - x;
            return Align(
              alignment: Alignment.topLeft,
              child: CompositedTransformFollower(
                link: _link,
                showWhenUnlinked: false,
                targetAnchor: expandLeft
                    ? Alignment.bottomRight
                    : Alignment.bottomLeft,
                followerAnchor: expandLeft
                    ? Alignment.bottomRight
                    : Alignment.bottomLeft,
                offset: Offset(expandLeft ? 0 : shift, 0),
                child: AppFadeTransition(
                  opacity: _sizeAnimation,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: radius,
                      boxShadow: [
                        BoxShadow(
                          color: cs.shadow.withValues(
                            alpha: isDark ? 0.28 : 0.12,
                          ),
                          blurRadius: 18,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: SizeTransition(
                      axis: expandSide ? Axis.horizontal : Axis.vertical,
                      axisAlignment: expandSide && !expandLeft ? -1 : 1,
                      fixedCrossAxisSizeFactor: 1,
                      sizeFactor: _sizeAnimation,
                    child: ClipPath(
                      clipper: _DockExtensionClipper(width, -shift, radius),
                      child: Focus(
                        focusNode: _controlsFocusNode,
                        canRequestFocus: false,
                        onFocusChange: (hasFocus) {
                          if (_controlsFocused == hasFocus) return;
                          _controlsFocused = hasFocus;
                          if (hasFocus) {
                            _dismissedByEscape = false;
                            _suppressReopenOnCardFocus = false;
                          }
                          _update();
                        },
                        child: MouseRegion(
                          onEnter: (_) {
                            _dismissedByEscape = false;
                            _overControls = true;
                            _update();
                          },
                          onExit: (_) {
                            _overControls = false;
                            _update();
                          },
                          child: SizedBox(
                            width: expandedWidth,
                            height: expandSide ? height : height + 48,
                            child: AppDockPanel(
                              radius: corner,
                              showTopHighlight: false,
                              child: Padding(
                                padding: EdgeInsets.only(
                                  left: expandSide && !expandLeft
                                      ? width + 4
                                      : 10,
                                  right: expandLeft ? width + 4 : 10,
                                  bottom: expandSide ? 0 : height,
                                ),
                                child: Center(child: _buildControls()),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
          child: CompositedTransformTarget(
            link: _link,
            child: Focus(
              focusNode: _cardFocusNode,
              canRequestFocus: false,
              onFocusChange: (hasFocus) {
                if (_cardFocused == hasFocus) return;
                _cardFocused = hasFocus;
                if (hasFocus) {
                  if (_suppressReopenOnCardFocus) {
                    _suppressReopenOnCardFocus = false;
                  } else {
                    _dismissedByEscape = false;
                  }
                } else {
                  _dismissedByEscape = false;
                  _suppressReopenOnCardFocus = false;
                }
                _update();
              },
              child: MouseRegion(
                onEnter: (event) {
                  if (event.kind != PointerDeviceKind.mouse ||
                      event.buttons != 0) {
                    return;
                  }
                  _dismissedByEscape = false;
                  _suppressReopenOnCardFocus = false;
                  _overCard = true;
                  _update();
                },
                onExit: (_) {
                  _overCard = false;
                  _dismissedByEscape = false;
                  _update();
                },
                child: Listener(
                  onPointerDown: (event) {
                    if (event.kind == PointerDeviceKind.mouse &&
                        event.buttons != kPrimaryMouseButton) {
                      return;
                    }
                    _close();
                  },
                  child: widget.child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// Leave the original dock visible and interactive, including its carousel.
class _DockExtensionClipper extends CustomClipper<Path> {
  const _DockExtensionClipper(this.width, this.left, this.radius);
  final BorderRadius radius;
  final double left;
  final double width;

  @override
  Path getClip(Size size) {
    const height = kActiveSessionCarouselDockHeight;
    final card = Rect.fromLTWH(left, size.height - height, width, height);
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(radius.toRRect(card));
  }

  @override
  bool shouldReclip(_DockExtensionClipper oldClipper) =>
      oldClipper.radius != radius ||
      oldClipper.width != width ||
      oldClipper.left != left;
}

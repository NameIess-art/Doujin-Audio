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
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  late final _animation = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.dismissed) {
        HardwareKeyboard.instance.removeHandler(_handleKey);
        _portal.hide();
      }
    });
  Timer? _delay;
  bool _overCard = false;
  bool _overControls = false;
  bool _focused = false;
  bool _seeking = false;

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
    if (!TickerMode.valuesOf(context).enabled) _delay?.cancel();
  }

  void _update() {
    _delay?.cancel();
    if (_overCard || _overControls || _focused) {
      if (_portal.isShowing) {
        _animation.forward();
      } else {
        _delay = Timer(const Duration(milliseconds: 250), () {
          if (!TickerMode.valuesOf(context).enabled) return;
          _portal.show();
          HardwareKeyboard.instance.addHandler(_handleKey);
          _animation.forward();
        });
      }
    } else if (!_seeking && _portal.isShowing) {
      _delay = Timer(const Duration(milliseconds: 350), _close);
    }
  }

  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        _seeking) {
      return false;
    }
    _close();
    return true;
  }

  void _close() {
    _delay?.cancel();
    _overControls = false;
    _focused = false;
    _animation.reverse();
  }

  void _endSeek() {
    _seeking = false;
    if (!_overCard && !_overControls && !_focused) _update();
  }

  @override
  void dispose() {
    _delay?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleKey);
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
        final radius = BorderRadius.circular(height / 2);
        return OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (context) => Align(
            alignment: Alignment.topLeft,
            child: CompositedTransformFollower(
              link: _link,
              showWhenUnlinked: false,
              targetAnchor: Alignment.bottomLeft,
              followerAnchor: Alignment.bottomLeft,
              child: SizeTransition(
                axis: narrow ? Axis.horizontal : Axis.vertical,
                axisAlignment: narrow ? -1 : 1,
                fixedCrossAxisSizeFactor: 1,
                sizeFactor: _animation.drive(
                  CurveTween(curve: kAppSpringCurve),
                ),
                child: ClipPath(
                  clipper: _DockExtensionClipper(width),
                  child: Focus(
                    canRequestFocus: false,
                    onFocusChange: (hasFocus) {
                      if (_focused == hasFocus) return;
                      _focused = hasFocus;
                      _update();
                    },
                    child: MouseRegion(
                      onEnter: (_) {
                        _overControls = true;
                        _update();
                      },
                      onExit: (_) {
                        _overControls = false;
                        _update();
                      },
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
                        child: SizedBox(
                          width: narrow ? width + 228 : width,
                          height: narrow ? height : height + 48,
                          child: AppDockPanel(
                            radius: height / 2,
                            showTopHighlight: false,
                            child: Padding(
                              padding: EdgeInsets.only(
                                left: narrow ? width + 4 : 10,
                                right: 10,
                                bottom: narrow ? 0 : height,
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
          child: CompositedTransformTarget(
            link: _link,
            child: Focus(
              canRequestFocus: false,
              onFocusChange: (hasFocus) {
                if (_focused == hasFocus) return;
                _focused = hasFocus;
                _update();
              },
              child: MouseRegion(
                onEnter: (event) {
                  if (event.kind != PointerDeviceKind.mouse ||
                      event.buttons != 0) {
                    return;
                  }
                  _overCard = true;
                  _update();
                },
                onExit: (_) {
                  _overCard = false;
                  _update();
                },
                child: Listener(
                  onPointerDown: (_) => _close(),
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

// Leave the original capsule visible and interactive, including its carousel.
class _DockExtensionClipper extends CustomClipper<Path> {
  const _DockExtensionClipper(this.width);
  final double width;

  @override
  Path getClip(Size size) {
    const height = kActiveSessionCarouselDockHeight;
    final card = Rect.fromLTWH(0, size.height - height, width, height);
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(
        RRect.fromRectAndRadius(card, const Radius.circular(height / 2)),
      );
  }

  @override
  bool shouldReclip(_DockExtensionClipper oldClipper) =>
      oldClipper.width != width;
}

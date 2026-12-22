import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_buttons.dart';
import 'app_glass_surface.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'windows_smooth_scroll_controller.dart';

class AppModalBackground extends StatefulWidget {
  const AppModalBackground({
    super.key,
    required this.animation,
    this.scrimKey,
    this.showScrim = true,
    this.curve = kAppSpringCurve,
    this.reverseCurve = Curves.easeInCubic,
    this.blurReverseCurve = Curves.easeInQuad,
  });

  final Animation<double> animation;
  final Key? scrimKey;
  final bool showScrim;
  final Curve curve;
  final Curve reverseCurve;
  final Curve blurReverseCurve;

  @override
  State<AppModalBackground> createState() => _AppModalBackgroundState();
}

class _AppModalBackgroundState extends State<AppModalBackground> {
  static const double _blurSigma = 8.0;
  static const int _blurSteps = 16;

  CurvedAnimation? _scrimCurved;
  CurvedAnimation? _blurCurved;
  late Animation<double> _scrimAnimation;
  late Animation<double> _blurAnimation;
  bool _blurListenerAttached = false;
  final ValueNotifier<int> _blurStep = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    _initAnimations();
  }

  int _computeBlurStep() =>
      (_blurSteps * _blurAnimation.value.clamp(0.0, 1.0)).round();

  void _syncBlurStep() {
    final next = _computeBlurStep();
    if (_blurStep.value != next) {
      _blurStep.value = next;
    }
  }

  void _detachBlurListener() {
    if (!_blurListenerAttached) return;
    _blurAnimation.removeListener(_syncBlurStep);
    _blurListenerAttached = false;
  }

  void _initAnimations() {
    _detachBlurListener();
    _disposeCurvedAnimations();
    _scrimCurved = widget.curve == widget.reverseCurve
        ? null
        : CurvedAnimation(
            parent: widget.animation,
            curve: widget.curve,
            reverseCurve: widget.reverseCurve,
          );
    _scrimAnimation =
        _scrimCurved ??
        widget.animation.drive(CurveTween(curve: widget.curve));

    if (widget.blurReverseCurve == widget.reverseCurve) {
      _blurCurved = null;
      _blurAnimation = _scrimAnimation;
    } else if (widget.curve == widget.blurReverseCurve) {
      _blurCurved = null;
      _blurAnimation = widget.animation.drive(CurveTween(curve: widget.curve));
    } else {
      _blurCurved = CurvedAnimation(
        parent: widget.animation,
        curve: widget.curve,
        reverseCurve: widget.blurReverseCurve,
      );
      _blurAnimation = _blurCurved!;
    }
    _blurAnimation.addListener(_syncBlurStep);
    _blurListenerAttached = true;
    _blurStep.value = _computeBlurStep();
  }

  void _disposeCurvedAnimations() {
    _scrimCurved?.dispose();
    _scrimCurved = null;
    _blurCurved?.dispose();
    _blurCurved = null;
  }

  @override
  void didUpdateWidget(covariant AppModalBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _initAnimations();
      return;
    }
    final curvesChanged =
        oldWidget.curve != widget.curve ||
        oldWidget.reverseCurve != widget.reverseCurve ||
        oldWidget.blurReverseCurve != widget.blurReverseCurve;
    if (!curvesChanged) return;

    // Retain CurvedAnimation's direction if a menu closes before fully opening.
    final canUpdateScrim =
        _scrimCurved != null && widget.curve != widget.reverseCurve;
    final canUpdateBlur =
        widget.blurReverseCurve == widget.reverseCurve
            ? canUpdateScrim
            : (_blurCurved != null && widget.curve != widget.blurReverseCurve);
    if (canUpdateScrim &&
        (widget.blurReverseCurve == widget.reverseCurve || canUpdateBlur)) {
      _scrimCurved!.curve = widget.curve;
      _scrimCurved!.reverseCurve = widget.reverseCurve;
      if (_blurCurved != null) {
        _blurCurved!.curve = widget.curve;
        _blurCurved!.reverseCurve = widget.blurReverseCurve;
      }
      _syncBlurStep();
      return;
    }
    _initAnimations();
  }

  @override
  void dispose() {
    _detachBlurListener();
    _disposeCurvedAnimations();
    _blurStep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scrim = kSecondaryOverlayConfig.scrimColor(context, 1.0);
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          Positioned.fill(
            child: ValueListenableBuilder<int>(
              valueListenable: _blurStep,
              builder: (context, blurStep, _) {
                if (blurStep <= 0) return const SizedBox.shrink();
                return RepaintBoundary(
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: AppGlassSurface.blurFilterFor(_blurSigma, blurStep / _blurSteps),
                      child: const SizedBox.expand(),
                    ),
                  ),
                );
              },
            ),
          ),
          if (widget.showScrim)
            // A solid scrim can blend directly without an opacity layer over
            // the same viewport that already needs a backdrop filter.
            CustomPaint(
              key: widget.scrimKey,
              painter: ModalScrimPainter(scrim, _scrimAnimation),
              child: const SizedBox.expand(),
            ),
        ],
      ),
    );
  }
}

class ModalScrimPainter extends CustomPainter {
  ModalScrimPainter(this.color, this.animation) : super(repaint: animation);

  final Color color;
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = color.a * animation.value.clamp(0.0, 1.0);
    if (alpha == 0) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = color.withValues(alpha: alpha),
    );
  }

  @override
  bool shouldRepaint(ModalScrimPainter oldDelegate) =>
      color != oldDelegate.color || animation != oldDelegate.animation;
}

class _MenuPage {
  _MenuPage({
    required this.content,
    required this.dismissible,
    required this.maxWidth,
    required this.padding,
    this.maxHeight,
    this.desktopMaxWidth,
    this.alignment = Alignment.center,
    this.avoidViewInsets = true,
  });

  final Widget content;
  final bool dismissible;
  final double maxWidth;
  final double? maxHeight;
  final double? desktopMaxWidth;
  final EdgeInsets padding;
  final Alignment alignment;
  final bool avoidViewInsets;
  late final result = Completer<Object?>();
}

class _AppDialogRoute<T> extends RawDialogRoute<T> {
  // Callbacks may retain the underlying page context instead of the menu's.
  static final _routes = Expando<List<_AppDialogRoute<dynamic>>>();

  static _AppDialogRoute<dynamic>? current(NavigatorState navigator) =>
      _routes[navigator]?.where((route) => route.isCurrent).lastOrNull;

  @override
  void install() {
    super.install();
    (_routes[navigator!] ??= []).add(this);
  }

  _AppDialogRoute({
    required super.pageBuilder,
    required super.barrierLabel,
    required super.barrierDismissible,
    required super.barrierColor,
    required super.transitionDuration,
    required super.transitionBuilder,
    required this.reverseTransitionDuration,
  });

  @override
  final Duration reverseTransitionDuration;

  final menus = ValueNotifier<List<_MenuPage>>(const []);
  Object? _localResult;
  bool _leavingForMenu = false;
  Animation<double>? _previousExit;

  // A result callback can open the next menu after Navigator.pop has already
  // started the exit. Keep the blur behind both surfaces until that exit ends.
  void _continueFrom(_AppDialogRoute<dynamic> previous) {
    _previousExit = previous.animation!..addStatusListener(_onPreviousExit);
    previous._fadeToMenu();
  }

  void _fadeToMenu() {
    _leavingForMenu = true;
    controller!.animateBack(0, duration: kAppFadeDuration);
    changedExternalState();
  }

  void _onPreviousExit(AnimationStatus status) {
    if (status != AnimationStatus.dismissed) return;
    _previousExit!.removeStatusListener(_onPreviousExit);
    _previousExit = null;
    changedExternalState();
  }

  Future<R?> openMenu<R>(
    _MenuPage page, {
    void Function(VoidCallback dismiss)? onDismissReady,
  }) async {
    var removed = false;
    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      onRemove: () {
        removed = true;
        menus.value = menus.value
            .where((item) => !identical(item, page))
            .toList(growable: false);
        if (!page.result.isCompleted) {
          page.result.complete(_localResult);
        }
      },
    );
    addLocalHistoryEntry(entry);
    menus.value = [...menus.value, page];
    onDismissReady?.call(() {
      if (removed || !isActive) return;
      removeLocalHistoryEntry(entry);
    });
    return await page.result.future as R?;
  }

  // A child picker can return a different type from the owning dialog.
  @override
  bool didPop(Object? result) {
    if (menus.value.isEmpty) return super.didPop(result as T?);
    _localResult = result;
    try {
      return super.didPop(null);
    } finally {
      _localResult = null;
    }
  }

  @override
  RoutePopDisposition get popDisposition =>
      menus.value.isNotEmpty ? RoutePopDisposition.pop : super.popDisposition;

  @override
  bool get barrierDismissible =>
      menus.value.lastOrNull?.dismissible ?? super.barrierDismissible;

  @override
  void dispose() {
    _previousExit?.removeStatusListener(_onPreviousExit);
    _routes[navigator!]?.remove(this);
    for (final page in menus.value) {
      page.result.complete(null);
    }
    menus.dispose();
    super.dispose();
  }
}

class _AppModalLayout extends StatelessWidget {
  const _AppModalLayout({
    required this.outerPadding,
    required this.avoidViewInsets,
    this.alignment = Alignment.center,
    required this.child,
  });

  final EdgeInsets outerPadding;
  final bool avoidViewInsets;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final insets = avoidViewInsets
        ? MediaQuery.viewInsetsOf(context)
        : EdgeInsets.zero;
    final safePadding = avoidViewInsets
        ? MediaQuery.viewPaddingOf(context)
        : MediaQuery.paddingOf(context);
    final media = MediaQuery.of(context);
    // Apply OS-driven keyboard viewInsets directly without an extra implicit
    // tween chase that lags behind platform IME frames.
    return CustomSingleChildLayout(
      delegate: _AppModalLayoutDelegate(
        safePadding: safePadding,
        outerPadding: outerPadding,
        insets: insets,
        alignment: alignment,
      ),
      child: MediaQuery(
        data: avoidViewInsets
            ? media.removeViewInsets(
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
              )
            : media.removePadding(
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
              ),
        child: child,
      ),
    );
  }
}

class _AppModalLayoutDelegate extends SingleChildLayoutDelegate {
  const _AppModalLayoutDelegate({
    required this.safePadding,
    required this.outerPadding,
    required this.insets,
    required this.alignment,
  });

  final EdgeInsets safePadding;
  final EdgeInsets outerPadding;
  final EdgeInsets insets;
  final Alignment alignment;

  Rect _availableRect(Size size) {
    final left = math.max(safePadding.left, insets.left) + outerPadding.left;
    final top = math.max(safePadding.top, insets.top) + outerPadding.top;
    final right =
        size.width -
        math.max(safePadding.right, insets.right) -
        outerPadding.right;
    final bottom =
        size.height -
        math.max(safePadding.bottom, insets.bottom) -
        (insets.bottom > safePadding.bottom
            ? math.min(outerPadding.bottom, 8.0)
            : outerPadding.bottom);
    return Rect.fromLTRB(
      left,
      top,
      math.max(left, right),
      math.max(top, bottom),
    );
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(_availableRect(constraints.biggest).size);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final available = _availableRect(size);
    final anchor = (safePadding + outerPadding).deflateRect(Offset.zero & size);
    // Keep the original anchor until the keyboard would cover the panel.
    final position =
        anchor.topLeft +
        alignment.alongOffset(
          Offset(
            anchor.width - childSize.width,
            anchor.height - childSize.height,
          ),
        );
    return Offset(
      position.dx.clamp(available.left, available.right - childSize.width),
      position.dy.clamp(available.top, available.bottom - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_AppModalLayoutDelegate oldDelegate) =>
      safePadding != oldDelegate.safePadding ||
      outerPadding != oldDelegate.outerPadding ||
      insets != oldDelegate.insets ||
      alignment != oldDelegate.alignment;
}

/// Mobile bottom sheets own a separate barrier and must wait for this one.
Future<void>? appMenuDismissal(BuildContext context) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = _AppDialogRoute._routes[navigator]?.lastOrNull;
  return route != null && !route.isActive ? route.completed : null;
}

const double kAppOverlayPanelMobileMaxWidth = 404;

Future<T?> showAppOverlayPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? barrierLabel,
  bool barrierDismissible = true,
  double mobileMaxWidth = kAppOverlayPanelMobileMaxWidth,
  double desktopMaxWidth = 472,
  double? maxHeight,
  Alignment mobileAlignment = Alignment.center,
  EdgeInsets? mobileOuterPadding,
  bool captureLocalThemes = false,
  bool avoidViewInsets = true,
}) {
  return _showMenu<T>(
    context: context,
    builder: builder,
    barrierLabel: barrierLabel,
    barrierDismissible: barrierDismissible,
    captureLocalThemes: captureLocalThemes,
    useRootNavigator: true,
    maxWidth: mobileMaxWidth,
    desktopMaxWidth: desktopMaxWidth,
    maxHeight: maxHeight,
    alignment: mobileAlignment,
    padding:
        mobileOuterPadding ??
        const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xl,
        ),
    avoidViewInsets: avoidViewInsets,
  );
}

Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  double maxWidth = 420,
  EdgeInsets outerPadding = const EdgeInsets.all(AppSpacing.xl),
  bool captureLocalThemes = true,
  void Function(VoidCallback dismiss)? onDismissReady,
}) {
  return _showMenu<T>(
    context: context,
    builder: builder,
    barrierDismissible: barrierDismissible,
    captureLocalThemes: captureLocalThemes,
    useRootNavigator: useRootNavigator,
    maxWidth: maxWidth,
    padding: outerPadding,
    onDismissReady: onDismissReady,
  );
}

Future<T?> _showMenu<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required bool barrierDismissible,
  required bool captureLocalThemes,
  required bool useRootNavigator,
  required double maxWidth,
  required EdgeInsets padding,
  String? barrierLabel,
  double? desktopMaxWidth,
  double? maxHeight,
  Alignment alignment = Alignment.center,
  bool avoidViewInsets = true,
  void Function(VoidCallback dismiss)? onDismissReady,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final themes = InheritedTheme.capture(
    from: captureLocalThemes ? context : navigator.context,
    to: navigator.context,
  );
  final panel = desktopMaxWidth != null;
  final parent = _AppDialogRoute.current(navigator);
  final content = Builder(
    builder: (context) {
      final widget = builder(context);
      // Material dialogs fill the available height with an Align.
      return !panel &&
              (widget is Dialog ||
                  widget is AlertDialog ||
                  widget is SimpleDialog)
          ? IntrinsicHeight(child: widget)
          : widget;
    },
  );
  final page = _MenuPage(
    desktopMaxWidth: desktopMaxWidth,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    padding: padding,
    alignment: alignment,
    avoidViewInsets: avoidViewInsets,
    dismissible: barrierDismissible,
    content: parent != null ? themes.wrap(content) : content,
  );
  if (parent != null) {
    return parent.openMenu<T>(page, onDismissReady: onDismissReady);
  }
  final effects = AppInteractionEffects.of(context);
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  final previous = _AppDialogRoute._routes[navigator]?.lastOrNull;
  final continuing =
      !reducedMotion &&
      previous != null &&
      !previous.isActive &&
      previous.animation?.status == AnimationStatus.reverse &&
      previous.animation!.value > 0;
  final enterDuration = continuing ? kAppFadeDuration : effects.overlayEnterDuration;
  late final _AppDialogRoute<T> route;
  route = _AppDialogRoute<T>(
    barrierLabel:
        barrierLabel ??
        MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierDismissible: barrierDismissible,
    barrierColor: Colors.transparent,
    transitionDuration: reducedMotion ? Duration.zero : enterDuration,
    reverseTransitionDuration: reducedMotion
        ? Duration.zero
        : effects.overlayExitDuration,
    pageBuilder: (_, animation, secondaryAnimation) => themes.wrap(
      ValueListenableBuilder<List<_MenuPage>>(
        valueListenable: route.menus,
        builder: (context, menus, _) {
          final current = menus.lastOrNull ?? page;
          final isWindows = Theme.of(context).platform == TargetPlatform.windows;
          final desktop =
              isWindows ||
              MediaQuery.sizeOf(context).width >= 760 ||
              MediaQuery.orientationOf(context) == Orientation.landscape;
          final outerPadding = current.desktopMaxWidth != null && desktop
              ? const EdgeInsets.all(28)
              : current.padding;
          final anchor = current.desktopMaxWidth != null && desktop
              ? Alignment.center
              : current.alignment;
          final duration = MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kAppFadeDuration;
          final switching = route._leavingForMenu || route._previousExit != null;
          final body = buildAppScaleFadeTransition(
            context: context,
            animation: animation,
            beginScale: switching ? 1 : 0.88,
            alignment: anchor,
            curve: switching ? kAppFadeCurve : effects.overlayCurve,
            reverseCurve: switching
                ? kAppFadeCurve
                : effects.overlayReverseCurve,
            child: AppSolidSurfaceScope(
              child: Material(
                type: MaterialType.transparency,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(
                    context,
                  ).copyWith(scrollbars: isWindows),
                  child: _MenuStack(
                    pages: [page, ...menus],
                    desktop: desktop,
                    duration: duration,
                  ),
                ),
              ),
            ),
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: current.dismissible
                      ? () => navigator.maybePop()
                      : null,
                  child: route._previousExit != null
                      ? const SizedBox.expand()
                      : AppModalBackground(
                          animation: route._leavingForMenu
                              ? kAlwaysCompleteAnimation
                              : animation,
                          scrimKey: panel
                              ? const ValueKey('app_overlay_panel_scrim')
                              : const ValueKey('app_dialog_scrim'),
                          curve: effects.overlayCurve,
                          reverseCurve: effects.overlayReverseCurve,
                        ),
                ),
              ),
              _AppModalLayout(
                outerPadding: outerPadding,
                alignment: anchor,
                avoidViewInsets: current.avoidViewInsets,
                child: body,
              ),
            ],
          );
        },
      ),
    ),
    transitionBuilder: (context, animation, secondaryAnimation, child) => child,
  );
  if (continuing) route._continueFrom(previous);
  onDismissReady?.call(() {
    if (route.isActive && navigator.mounted) {
      navigator.removeRoute(route);
    }
  });
  return navigator.push<T>(route);
}

class _MenuStack extends StatefulWidget {
  const _MenuStack({
    required this.pages,
    required this.desktop,
    required this.duration,
  });

  final List<_MenuPage> pages;
  final bool desktop;
  final Duration duration;

  @override
  State<_MenuStack> createState() => _MenuStackState();
}

class _MenuStackState extends State<_MenuStack>
    with SingleTickerProviderStateMixin {
  _MenuPage? _outgoing;
  late final AnimationController _transitionController;
  late final CurvedAnimation _incomingOpacity;
  late final Animation<double> _outgoingOpacity;

  @override
  void initState() {
    super.initState();
    _transitionController = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: 1,
    )..addStatusListener(_handleTransitionStatus);
    _incomingOpacity = CurvedAnimation(
      parent: _transitionController,
      curve: kAppFadeCurve,
    );
    _outgoingOpacity = ReverseAnimation(_incomingOpacity);
  }

  void _handleTransitionStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _outgoing != null && mounted) {
      setState(() => _outgoing = null);
    }
  }

  @override
  void didUpdateWidget(_MenuStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _transitionController.duration = widget.duration;
    }
    if (widget.duration == Duration.zero) {
      _outgoing = null;
      _transitionController.value = 1;
    } else if (oldWidget.pages.last != widget.pages.last) {
      final reversing = widget.pages.last == _outgoing;
      _outgoing = oldWidget.pages.last;
      _transitionController.forward(
        from: reversing ? 1 - _transitionController.value : 0,
      );
    }
  }

  @override
  void dispose() {
    _incomingOpacity.dispose();
    _transitionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.pages;
    final outgoing = _outgoing;
    final stack = Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        for (final page in pages) _buildPage(page),
        if (outgoing != null && !pages.contains(outgoing)) _buildPage(outgoing),
      ],
    );
    // Panels that own keyboard avoidance already animate their surface size.
    if (!pages.first.avoidViewInsets || widget.duration == Duration.zero) {
      return stack;
    }
    return AnimatedSize(
      duration: widget.duration,
      curve: kAppFadeCurve,
      child: stack,
    );
  }

  Widget _buildPage(_MenuPage page) {
    final active = widget.pages.last == page;
    final leaving = page == _outgoing;
    final opacity = active
        ? (_outgoing == null ? kAlwaysCompleteAnimation : _incomingOpacity)
        : (leaving ? _outgoingOpacity : kAlwaysDismissedAnimation);
    return Offstage(
      key: ObjectKey(page),
      offstage: !active && !leaving,
      // Only the current page determines the shared menu's target size.
      child: Align(
        widthFactor: active ? 1 : 0,
        heightFactor: active ? 1 : 0,
        child: _MenuPageOpacity(
          opacity: opacity,
          child: buildAppPageActivity(
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: widget.desktop
                    ? page.desktopMaxWidth ?? page.maxWidth
                    : page.maxWidth,
                maxHeight: page.maxHeight ?? double.infinity,
              ),
              child: page.content,
            ),
            interactive: active,
            tickersEnabled: active || leaving,
          ),
        ),
      ),
    );
  }
}

class _MenuPageOpacity extends SingleChildRenderObjectWidget {
  const _MenuPageOpacity({required this.opacity, super.child});

  final Animation<double> opacity;

  @override
  RenderAnimatedOpacity createRenderObject(BuildContext context) =>
      RenderAnimatedOpacity(opacity: opacity);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderAnimatedOpacity renderObject,
  ) {
    renderObject.opacity = opacity;
  }
}

class AppDialog extends StatelessWidget {
  const AppDialog({
    super.key,
    required this.title,
    required this.content,
    this.icon,
    this.accentColor,
    this.actions,
    this.scrollable = false,
    this.contentPadding = const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
  });

  final String title;
  final Widget content;
  final IconData? icon;
  final Color? accentColor;
  final Widget? actions;
  final bool scrollable;
  final EdgeInsetsGeometry contentPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final borderRadius = BorderRadius.circular(tokens.radiusOverlay);
    final resolvedAccentColor = accentColor ?? cs.primary;
    const horizontalPadding = EdgeInsets.symmetric(horizontal: AppSpacing.lg);

    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: title,
      child: Container(
        key: const ValueKey('app_dialog_surface'),
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: appOverlayBoxShadows(cs),
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border.all(
              color: appOverlayBorderColor(cs, tokens, elevated: true),
            ),
          ),
          child: AppGlassSurface(
            enabled: false,
            backgroundColor: appFloatingSurfaceColor(cs),
            borderRadius: borderRadius,
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              removeBottom: true,
              removeLeft: true,
              removeRight: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: horizontalPadding,
                      child: icon != null
                          ? AppEditPanelHeader(
                              icon: icon,
                              title: title,
                              accentColor: resolvedAccentColor,
                            )
                          : Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight:
                                    theme.platform == TargetPlatform.windows
                                    ? FontWeight.w600
                                    : FontWeight.w800,
                              ),
                            ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    Flexible(
                      // Paint row ink above the dialog surface.
                      child: Material(
                        type: MaterialType.transparency,
                        child: scrollable
                            ? SingleChildScrollView(
                                padding: contentPadding,
                                child: content,
                              ).withWindowsSmoothScroll()
                            : Padding(padding: contentPadding, child: content),
                      ),
                    ),
                    if (actions != null) ...[
                      const SizedBox(height: AppSpacing.lg),
                      Padding(
                        padding: horizontalPadding,
                        child: actions!,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AppEditPanelHeader extends StatelessWidget {
  const AppEditPanelHeader({
    super.key,
    this.iconKey,
    this.icon,
    this.iconWidget,
    required this.title,
    this.subtitle,
    this.accentColor,
    this.titleColor,
    this.maxLines = 2,
  }) : assert(icon != null || iconWidget != null);

  final Key? iconKey;
  final IconData? icon;
  final Widget? iconWidget;
  final String title;
  final String? subtitle;
  final Color? accentColor;
  final Color? titleColor;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final accent = accentColor ?? cs.primary;
    final subtitleText = subtitle;
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(
              AppDesignTokens.of(context).radiusSmall,
            ),
          ),
          child: iconWidget == null
              ? Icon(
                  icon,
                  key: iconKey,
                  color: accent,
                  size: AppDesignTokens.opticalIconSize(icon, 22),
                )
              : Center(
                  key: iconKey,
                  child: IconTheme.merge(
                    data: IconThemeData(color: accent, size: 22),
                    child: iconWidget!,
                  ),
                ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: titleColor,
                  fontWeight: isWindows ? FontWeight.w600 : FontWeight.w800,
                ),
              ),
              if (subtitleText != null && subtitleText.isNotEmpty)
                Text(
                  subtitleText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontWeight: isWindows ? FontWeight.w400 : FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class AppDialogActions extends StatelessWidget {
  const AppDialogActions({
    super.key,
    required this.children,
    this.leading,
    this.forceVertical = false,
  });

  final List<Widget> children;
  final Widget? leading;
  final bool forceVertical;

  @override
  Widget build(BuildContext context) {
    assert(children.isNotEmpty);

    final actions = forceVertical
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < children.length; index++) ...[
                SizedBox(width: double.infinity, child: children[index]),
                if (index != children.length - 1)
                  const SizedBox(height: AppSpacing.sm),
              ],
            ],
          )
        : SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: children,
            ),
          );
    final leading = this.leading;
    return AppModalActionStyleScope(
      child: leading == null
          ? actions
          : Row(
              spacing: AppSpacing.xs,
              children: [leading, Expanded(child: actions)],
            ),
    );
  }
}

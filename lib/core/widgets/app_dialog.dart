import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_buttons.dart';
import 'app_glass_surface.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'windows_smooth_scroll_controller.dart';

final Expando<Set<ModalRoute<dynamic>>> _activeBottomSheetRoutes =
    Expando<Set<ModalRoute<dynamic>>>();

/// Tracks an active mobile bottom sheet route so centered dialogs opened above
/// it avoid stacking a second full-strength blur and scrim layer.
void registerActiveAppBottomSheetRoute(
  NavigatorState navigator,
  ModalRoute<dynamic> route,
) {
  (_activeBottomSheetRoutes[navigator] ??= <ModalRoute<dynamic>>{}).add(route);
}

void unregisterActiveAppBottomSheetRoute(
  NavigatorState navigator,
  ModalRoute<dynamic> route,
) {
  _activeBottomSheetRoutes[navigator]?.remove(route);
}

bool _hasActiveBottomSheet(NavigatorState navigator) =>
    _activeBottomSheetRoutes[navigator]?.any((route) => route.isActive) ??
    false;

class AppModalBackground extends StatefulWidget {
  const AppModalBackground({
    super.key,
    required this.animation,
    this.scrimKey,
    this.showScrim = true,
    this.showBlur = true,
    this.scrimOpacityScale = 1.0,
    this.curve = kAppSpringCurve,
    this.reverseCurve = Curves.easeInCubic,
    this.blurReverseCurve = Curves.easeInQuad,
  });

  final Animation<double> animation;
  final Key? scrimKey;
  final bool showScrim;
  final bool showBlur;
  final double scrimOpacityScale;
  final Curve curve;
  final Curve reverseCurve;
  final Curve blurReverseCurve;

  @override
  State<AppModalBackground> createState() => _AppModalBackgroundState();
}

class _AppModalBackgroundState extends State<AppModalBackground> {
  static const double _blurSigma = AppGlassBlur.modal;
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
        _scrimCurved ?? widget.animation.drive(CurveTween(curve: widget.curve));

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
    if (widget.showBlur) {
      _blurAnimation.addListener(_syncBlurStep);
      _blurListenerAttached = true;
      _blurStep.value = _computeBlurStep();
    } else {
      _blurStep.value = 0;
    }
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
    if (oldWidget.animation != widget.animation ||
        oldWidget.showBlur != widget.showBlur) {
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
    final canUpdateBlur = widget.blurReverseCurve == widget.reverseCurve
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
    final baseScrim = kSecondaryOverlayConfig.scrimColor(context, 1.0);
    final scrim = widget.scrimOpacityScale >= 0.999
        ? baseScrim
        : baseScrim.withValues(
            alpha: (baseScrim.a * widget.scrimOpacityScale).clamp(0.0, 1.0),
          );
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          if (widget.showBlur)
            Positioned.fill(
              child: ValueListenableBuilder<int>(
                valueListenable: _blurStep,
                builder: (context, blurStep, _) {
                  if (blurStep <= 0) return const SizedBox.shrink();
                  return RepaintBoundary(
                    child: ClipRect(
                      child: BackdropFilter(
                        filter: AppGlassSurface.blurFilterFor(
                          _blurSigma,
                          blurStep / _blurSteps,
                        ),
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

/// Identity-bound handle for a centered menu entry opened via [showAppDialog]
/// or [showAppOverlayPanel].
///
/// Asynchronous callbacks should close their own menu through this handle
/// instead of calling [Navigator.pop] directly so late completions can never
/// dismiss a parent or unrelated menu sharing the same dialog route.
class AppMenuHandle {
  AppMenuHandle._({
    required bool Function() isActive,
    required bool Function() isCurrent,
    required void Function(Object? result) dismiss,
  }) : _isActive = isActive,
       _isCurrent = isCurrent,
       _dismiss = dismiss;

  final bool Function() _isActive;
  final bool Function() _isCurrent;
  final void Function(Object? result) _dismiss;
  bool _dismissed = false;

  bool get isActive => !_dismissed && _isActive();
  bool get isCurrent => !_dismissed && _isCurrent();

  void _markDismissed() {
    _dismissed = true;
  }

  void dismiss([Object? result]) {
    if (_dismissed) return;
    _dismissed = true;
    _dismiss(result);
  }

  static AppMenuHandle? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AppMenuPageScope>()?.handle;

  static AppMenuHandle? readOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_AppMenuPageScope>()?.handle;

  static void dismissOf(BuildContext context, [Object? result]) {
    final handle = readOf(context);
    if (handle != null) {
      handle.dismiss(result);
      return;
    }
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent) {
      Navigator.of(context).pop(result);
    }
  }
}

class _AppMenuPageScope extends InheritedWidget {
  const _AppMenuPageScope({
    required this.page,
    required this.handle,
    required super.child,
  });

  final _MenuPage page;
  final AppMenuHandle handle;

  @override
  bool updateShouldNotify(_AppMenuPageScope oldWidget) =>
      !identical(page, oldWidget.page) || !identical(handle, oldWidget.handle);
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
  late final AppMenuHandle handle;
  late final result = Completer<Object?>();
  LocalHistoryEntry? _historyEntry;
  bool _dismissed = false;
  Object? _pendingResult;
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
    required _MenuPage rootPage,
    required super.pageBuilder,
    required super.barrierLabel,
    required super.barrierDismissible,
    required super.barrierColor,
    required super.transitionDuration,
    required super.transitionBuilder,
    required this.reverseTransitionDuration,
  }) : _rootPage = rootPage {
    _rootPage.handle = AppMenuHandle._(
      isActive: () => isActive && !_rootDismissed,
      isCurrent: () => isCurrent && menus.value.isEmpty && !_rootDismissed,
      dismiss: _dismissRoot,
    );
  }

  final _MenuPage _rootPage;

  @override
  final Duration reverseTransitionDuration;

  final menus = ValueNotifier<List<_MenuPage>>(const []);
  final Map<PopEntry<Object?>, _MenuPage?> _pagePopEntries =
      <PopEntry<Object?>, _MenuPage?>{};
  Object? _localResult;
  bool _rootDismissed = false;
  T? _pendingRootResult;
  bool _leavingForMenu = false;
  Animation<double>? _handoffBackground;
  Animation<double>? _previousExit;

  _MenuPage get _activePage => menus.value.lastOrNull ?? _rootPage;

  // A result callback can open the next menu after Navigator.pop has already
  // started the exit. Keep the blur behind both surfaces until that exit ends.
  void _continueFrom(
    _AppDialogRoute<dynamic> previous, {
    required Duration duration,
    required Curve reverseCurve,
  }) {
    _previousExit = previous.animation!..addStatusListener(_onPreviousExit);
    previous._fadeToMenu(
      duration: duration,
      handoff: animation!,
      reverseCurve: reverseCurve,
    );
  }

  void _fadeToMenu({
    required Duration duration,
    required Animation<double> handoff,
    required Curve reverseCurve,
  }) {
    _leavingForMenu = true;
    final raw = (animation?.value ?? 1.0).clamp(0.0, 1.0);
    // Match the exact visual scrim progress rendered under the reverse curve so
    // frame 0 of the handoff never jumps upward when switching curves.
    final visualStart = raw >= 0.999
        ? 1.0
        : (1.0 - reverseCurve.transform(1.0 - raw)).clamp(0.0, 1.0);
    _handoffBackground = visualStart >= 0.999
        ? kAlwaysCompleteAnimation
        : handoff.drive(
            Tween<double>(
              begin: visualStart,
              end: 1.0,
            ).chain(CurveTween(curve: kAppFadeCurve)),
          );
    controller!.animateBack(0, duration: duration);
    changedExternalState();
  }

  void _onPreviousExit(AnimationStatus status) {
    if (status != AnimationStatus.dismissed) return;
    _previousExit!.removeStatusListener(_onPreviousExit);
    _previousExit = null;
    changedExternalState();
  }

  void _dismissRoot(Object? result) {
    if (_rootDismissed) return;
    _rootDismissed = true;
    _rootPage._dismissed = true;
    _rootPage.handle._markDismissed();
    if (result is T) {
      _pendingRootResult = result;
    }
    if (!isActive) return;
    if (menus.value.isEmpty) {
      _closeDismissedRoot();
    }
  }

  void _closeDismissedRoot() {
    final nav = navigator;
    if (!isActive || nav == null || !nav.mounted || menus.value.isNotEmpty) {
      return;
    }
    if (isCurrent) {
      nav.pop<T>(_pendingRootResult);
    } else {
      nav.removeRoute(this);
    }
  }

  void _dismissMenuPage(_MenuPage page, Object? result) {
    if (page._dismissed) return;
    page._dismissed = true;
    page.handle._markDismissed();
    page._pendingResult = result;
    if (!isActive) {
      if (!page.result.isCompleted) {
        page.result.complete(result);
      }
      return;
    }
    final entry = page._historyEntry;
    if (entry != null) {
      removeLocalHistoryEntry(entry);
    }
  }

  Future<R?> openMenu<R>(
    _MenuPage page, {
    void Function(VoidCallback dismiss)? onDismissReady,
  }) async {
    page.handle = AppMenuHandle._(
      isActive: () =>
          isActive && !page._dismissed && menus.value.contains(page),
      isCurrent: () =>
          isCurrent &&
          !page._dismissed &&
          identical(menus.value.lastOrNull, page),
      dismiss: (result) => _dismissMenuPage(page, result),
    );
    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      onRemove: () {
        page._dismissed = true;
        page.handle._markDismissed();
        page._historyEntry = null;
        menus.value = menus.value
            .where((item) => !identical(item, page))
            .toList(growable: false);
        if (!page.result.isCompleted) {
          page.result.complete(page._pendingResult ?? _localResult);
        }
        changedInternalState();
        if (menus.value.isEmpty && _rootDismissed && isActive) {
          scheduleMicrotask(_closeDismissedRoot);
        }
      },
    );
    page._historyEntry = entry;
    addLocalHistoryEntry(entry);
    menus.value = [...menus.value, page];
    changedInternalState();
    onDismissReady?.call(() => page.handle.dismiss());
    return await page.result.future as R?;
  }

  @override
  void registerPopEntry(PopEntry<Object?> popEntry) {
    _MenuPage? owner;
    if (popEntry case final State state when state.mounted) {
      owner = state.context
          .getInheritedWidgetOfExactType<_AppMenuPageScope>()
          ?.page;
    }
    _pagePopEntries[popEntry] = owner;
    super.registerPopEntry(popEntry);
  }

  @override
  void unregisterPopEntry(PopEntry<Object?> popEntry) {
    _pagePopEntries.remove(popEntry);
    super.unregisterPopEntry(popEntry);
  }

  // A child picker can return a different type from the owning dialog.
  @override
  bool didPop(Object? result) {
    if (menus.value.isEmpty) {
      _rootDismissed = true;
      _rootPage._dismissed = true;
      _rootPage.handle._markDismissed();
      return super.didPop(result as T?);
    }
    final top = menus.value.last;
    _localResult = result;
    final poppedRoute = () {
      try {
        return super.didPop(null);
      } finally {
        _localResult = null;
      }
    }();
    // LocalHistoryRoute.didPop returns false so Navigator does not invoke
    // route.onPopInvokedWithResult; dispatch directly to the popped child page.
    if (!poppedRoute) {
      _notifyPopEntries(top, didPop: true, result: result);
    }
    return poppedRoute;
  }

  void _notifyPopEntries(
    _MenuPage target, {
    required bool didPop,
    required Object? result,
  }) {
    final entries = [
      for (final entry in _pagePopEntries.entries)
        if (identical(entry.value ?? _rootPage, target)) entry.key,
    ];
    for (final popEntry in entries) {
      popEntry.onPopInvokedWithResult(didPop, result);
    }
  }

  // Deliberately avoids super.onPopInvokedWithResult because ModalRoute would
  // broadcast to inactive parent PopScope entries sharing this dialog route.
  @override
  // ignore: must_call_super
  void onPopInvokedWithResult(bool didPop, T? result) {
    _notifyPopEntries(
      didPop ? _rootPage : _activePage,
      didPop: didPop,
      result: result,
    );
  }

  @override
  RoutePopDisposition get popDisposition {
    final active = _activePage;
    var inactiveBlocked = false;
    for (final entry in _pagePopEntries.entries) {
      final owner = entry.value ?? _rootPage;
      if (!entry.key.canPopNotifier.value) {
        if (identical(owner, active)) {
          return RoutePopDisposition.doNotPop;
        }
        inactiveBlocked = true;
      }
    }
    if (menus.value.isNotEmpty) return RoutePopDisposition.pop;
    if (inactiveBlocked) return RoutePopDisposition.pop;
    return super.popDisposition;
  }

  @override
  bool get barrierDismissible =>
      menus.value.lastOrNull?.dismissible ?? super.barrierDismissible;

  @override
  void dispose() {
    _previousExit?.removeStatusListener(_onPreviousExit);
    _routes[navigator!]?.remove(this);
    _rootDismissed = true;
    _rootPage._dismissed = true;
    _rootPage.handle._markDismissed();
    for (final page in menus.value) {
      page._dismissed = true;
      page.handle._markDismissed();
      if (!page.result.isCompleted) {
        page.result.complete(null);
      }
    }
    _pagePopEntries.clear();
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
    // Apply OS-driven keyboard viewInsets directly without an extra implicit
    // tween chase that lags behind platform IME frames.
    return CustomSingleChildLayout(
      delegate: _AppModalLayoutDelegate(
        safePadding: safePadding,
        outerPadding: outerPadding,
        insets: insets,
        alignment: alignment,
      ),
      child: avoidViewInsets
          ? MediaQuery.removeViewInsets(
              context: context,
              removeLeft: true,
              removeTop: true,
              removeRight: true,
              removeBottom: true,
              child: child,
            )
          : MediaQuery.removePadding(
              context: context,
              removeLeft: true,
              removeTop: true,
              removeRight: true,
              removeBottom: true,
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
    // Tighten vertical outer padding on short viewports (such as landscape
    // mobile) so modal content retains usable height.
    final compactHeight = size.height < 520;
    final topPad = compactHeight
        ? math.min(outerPadding.top, AppSpacing.sm)
        : outerPadding.top;
    final bottomPad = insets.bottom > safePadding.bottom
        ? math.min(outerPadding.bottom, 8.0)
        : (compactHeight
              ? math.min(outerPadding.bottom, AppSpacing.sm)
              : outerPadding.bottom);
    final left = math.max(safePadding.left, insets.left) + outerPadding.left;
    final top = math.max(safePadding.top, insets.top) + topPad;
    final right =
        size.width -
        math.max(safePadding.right, insets.right) -
        outerPadding.right;
    final bottom =
        size.height - math.max(safePadding.bottom, insets.bottom) - bottomPad;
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
      position.dx.clamp(
        available.left,
        math.max(available.left, available.right - childSize.width),
      ),
      position.dy.clamp(
        available.top,
        math.max(available.top, available.bottom - childSize.height),
      ),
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

/// Canonical logical max-width tiers for centered modal menus.
abstract final class AppModalWidth {
  /// Confirmations, single-field inputs, and compact pickers.
  static const double compact = 420;

  /// Standard settings, overlay panels, and medium edit forms.
  static const double standard = 472;

  /// Rich forms, reviews, and date range pickers.
  static const double wide = 540;

  /// Wide reference tools such as the keyboard shortcuts table.
  static const double expanded = 680;
}

Future<T?> showAppOverlayPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? barrierLabel,
  bool barrierDismissible = true,
  double mobileMaxWidth = kAppOverlayPanelMobileMaxWidth,
  double desktopMaxWidth = AppModalWidth.standard,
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
  double maxWidth = AppModalWidth.compact,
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
  final overActiveSheet = _hasActiveBottomSheet(navigator);
  final enterDuration = continuing
      ? effects.menuSwitchEnterDuration
      : effects.overlayEnterDuration;
  late final _AppDialogRoute<T> route;
  route = _AppDialogRoute<T>(
    rootPage: page,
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
          final isWindows =
              Theme.of(context).platform == TargetPlatform.windows;
          final viewportSize = MediaQuery.sizeOf(context);
          final desktop =
              isWindows ||
              viewportSize.width >= 760 ||
              MediaQuery.orientationOf(context) == Orientation.landscape;
          final compactHeight = viewportSize.height < 520;
          final outerPadding = current.desktopMaxWidth != null && desktop
              ? (compactHeight
                    ? const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xl,
                        vertical: AppSpacing.sm,
                      )
                    : const EdgeInsets.all(AppSpacing.xl))
              : current.padding;
          final anchor = current.desktopMaxWidth != null && desktop
              ? Alignment.center
              : current.alignment;
          final disableAnimations = MediaQuery.disableAnimationsOf(context);
          final switchEnterDuration = disableAnimations
              ? Duration.zero
              : effects.menuSwitchEnterDuration;
          final switchExitDuration = disableAnimations
              ? Duration.zero
              : effects.menuSwitchExitDuration;
          final switching =
              route._leavingForMenu || route._previousExit != null;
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
                    enterDuration: switchEnterDuration,
                    exitDuration: switchExitDuration,
                    routeIsActive: route.isActive,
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
                              ? (route._handoffBackground ??
                                    kAlwaysCompleteAnimation)
                              : animation,
                          showBlur: !overActiveSheet,
                          scrimOpacityScale: overActiveSheet ? 0.45 : 1.0,
                          scrimKey: panel
                              ? const ValueKey('app_overlay_panel_scrim')
                              : const ValueKey('app_dialog_scrim'),
                          curve: route._leavingForMenu
                              ? Curves.linear
                              : effects.overlayCurve,
                          reverseCurve: route._leavingForMenu
                              ? Curves.linear
                              : effects.overlayReverseCurve,
                          blurReverseCurve: route._leavingForMenu
                              ? Curves.linear
                              : Curves.easeInQuad,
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
  final future = navigator.push<T>(route);
  if (continuing) {
    route._continueFrom(
      previous,
      duration: enterDuration,
      reverseCurve: effects.overlayReverseCurve,
    );
  }
  onDismissReady?.call(() => page.handle.dismiss());
  return future;
}

class _OutgoingMenu {
  _OutgoingMenu({
    required this.page,
    required this.startOpacity,
    required Animation<double> reverseProgress,
  }) : opacity = startOpacity >= 0.999
           ? reverseProgress
           : reverseProgress.drive(
               Tween<double>(begin: 0.0, end: startOpacity),
             );

  final _MenuPage page;
  final double startOpacity;
  final Animation<double> opacity;
}

class _MenuStack extends StatefulWidget {
  const _MenuStack({
    required this.pages,
    required this.desktop,
    required this.enterDuration,
    required this.exitDuration,
    required this.routeIsActive,
  });

  final List<_MenuPage> pages;
  final bool desktop;
  final Duration enterDuration;
  final Duration exitDuration;
  final bool routeIsActive;

  @override
  State<_MenuStack> createState() => _MenuStackState();
}

class _MenuStackState extends State<_MenuStack>
    with SingleTickerProviderStateMixin {
  final List<_OutgoingMenu> _outgoing = <_OutgoingMenu>[];
  late final AnimationController _transitionController;
  late final CurvedAnimation _incomingProgress;
  late final Animation<double> _outgoingProgress;
  double _incomingStartOpacity = 1.0;
  Animation<double> _incomingOpacity = kAlwaysCompleteAnimation;
  late Duration _activeDuration = widget.enterDuration;

  @override
  void initState() {
    super.initState();
    _transitionController = AnimationController(
      vsync: this,
      duration: widget.enterDuration,
      value: 1,
    )..addStatusListener(_handleTransitionStatus);
    _incomingProgress = CurvedAnimation(
      parent: _transitionController,
      curve: kAppFadeCurve,
    );
    _outgoingProgress = ReverseAnimation(_incomingProgress);
  }

  void _handleTransitionStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        _outgoing.isNotEmpty &&
        mounted) {
      setState(() {
        _outgoing.clear();
        _incomingStartOpacity = 1.0;
        _incomingOpacity = kAlwaysCompleteAnimation;
      });
    }
  }

  @override
  void didUpdateWidget(_MenuStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enterDuration == Duration.zero &&
        widget.exitDuration == Duration.zero) {
      _outgoing.clear();
      _incomingStartOpacity = 1.0;
      _incomingOpacity = kAlwaysCompleteAnimation;
      _activeDuration = Duration.zero;
      _transitionController.duration = Duration.zero;
      _transitionController.value = 1;
      return;
    }
    if (oldWidget.pages.last != widget.pages.last) {
      final t = _incomingProgress.value.clamp(0.0, 1.0);
      final oldActive = oldWidget.pages.last;
      final nextActive = widget.pages.last;
      final oldActiveOpacity = _outgoing.isEmpty
          ? 1.0
          : lerpDouble(_incomingStartOpacity, 1.0, t)!;

      var nextStart = 0.0;
      final retained = <_OutgoingMenu>[];
      for (final item in _outgoing) {
        final currentOpacity = item.startOpacity * (1.0 - t);
        if (identical(item.page, nextActive)) {
          nextStart = currentOpacity;
        } else if (currentOpacity > 0.001 && !identical(item.page, oldActive)) {
          retained.add(
            _OutgoingMenu(
              page: item.page,
              startOpacity: currentOpacity,
              reverseProgress: _outgoingProgress,
            ),
          );
        }
      }
      if (oldActiveOpacity > 0.001) {
        retained.add(
          _OutgoingMenu(
            page: oldActive,
            startOpacity: oldActiveOpacity,
            reverseProgress: _outgoingProgress,
          ),
        );
      }

      final pushing = widget.pages.length >= oldWidget.pages.length;
      final duration = pushing ? widget.enterDuration : widget.exitDuration;
      _activeDuration = duration;
      _outgoing
        ..clear()
        ..addAll(retained);
      if (duration == Duration.zero) {
        _outgoing.clear();
        _incomingStartOpacity = 1.0;
        _incomingOpacity = kAlwaysCompleteAnimation;
        _transitionController.duration = Duration.zero;
        _transitionController.value = 1;
      } else {
        _incomingStartOpacity = nextStart;
        _incomingOpacity = nextStart <= 0.001
            ? _incomingProgress
            : _incomingProgress.drive(
                Tween<double>(begin: nextStart, end: 1.0),
              );
        _transitionController.duration = duration;
        _transitionController.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _incomingProgress.dispose();
    _transitionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.pages;
    final outgoingByPage = <_MenuPage, _OutgoingMenu>{
      for (final item in _outgoing) item.page: item,
    };
    final stack = Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        for (final page in pages) _buildPage(page, outgoingByPage[page]),
        for (final item in _outgoing)
          if (!pages.contains(item.page)) _buildPage(item.page, item),
      ],
    );
    // Panels that own keyboard avoidance already animate their surface size.
    if (!pages.first.avoidViewInsets || _activeDuration == Duration.zero) {
      return stack;
    }
    return AnimatedSize(
      clipBehavior: Clip.none,
      duration: _activeDuration,
      curve: kAppFadeCurve,
      child: stack,
    );
  }

  Widget _buildPage(_MenuPage page, _OutgoingMenu? outgoing) {
    final active =
        widget.pages.last == page && !(page._dismissed && widget.routeIsActive);
    final leaving = outgoing != null;
    final opacity = active
        ? (_outgoing.isEmpty ? kAlwaysCompleteAnimation : _incomingOpacity)
        : (leaving ? outgoing.opacity : kAlwaysDismissedAnimation);
    return Offstage(
      key: ObjectKey(page),
      offstage: !active && !leaving,
      // Only the current page determines the shared menu's target size.
      child: Align(
        widthFactor: active ? 1 : 0,
        heightFactor: active ? 1 : 0,
        child: _MenuPageOpacity(
          opacity: opacity,
          child: _AppMenuPageScope(
            page: page,
            handle: page.handle,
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

/// Shared elevated floating surface for centered dialogs, overlay panels,
/// edit panels, and Windows centered sheets.
class AppModalSurface extends StatelessWidget {
  const AppModalSurface({
    super.key,
    this.surfaceKey,
    this.backgroundColor,
    this.border,
    this.shape,
    this.clipBehavior,
    required this.child,
  });

  final Key? surfaceKey;
  final Color? backgroundColor;
  final BoxBorder? border;
  final ShapeBorder? shape;
  final Clip? clipBehavior;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final borderRadius = BorderRadius.circular(tokens.radiusOverlay);
    final resolvedBackground = backgroundColor ?? appFloatingSurfaceColor(cs);
    final customShape = shape;
    if (customShape != null) {
      final shadowRadius = customShape is RoundedRectangleBorder
          ? customShape.borderRadius
          : borderRadius;
      return DecoratedBox(
        key: surfaceKey,
        decoration: BoxDecoration(
          borderRadius: shadowRadius,
          boxShadow: appOverlayBoxShadows(cs),
        ),
        child: Material(
          color: resolvedBackground,
          surfaceTintColor: Colors.transparent,
          shape: customShape,
          clipBehavior: clipBehavior ?? Clip.antiAlias,
          child: child,
        ),
      );
    }

    return Container(
      key: surfaceKey,
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: appOverlayBoxShadows(cs),
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          border:
              border ??
              Border.all(
                color: appOverlayBorderColor(cs, tokens, elevated: true),
              ),
        ),
        child: AppGlassSurface(
          enabled: false,
          backgroundColor: resolvedBackground,
          borderRadius: borderRadius,
          child: Material(
            type: MaterialType.transparency,
            shape: RoundedRectangleBorder(borderRadius: borderRadius),
            // AppGlassSurface already clips to borderRadius; avoid double AA clip.
            clipBehavior: clipBehavior ?? Clip.none,
            child: child,
          ),
        ),
      ),
    );
  }
}

class AppDialog extends StatefulWidget {
  const AppDialog({
    super.key,
    required this.title,
    required this.content,
    this.icon,
    this.accentColor,
    this.trailing,
    this.actions,
    this.scrollable = false,
    this.contentPadding = const EdgeInsets.symmetric(
      horizontal: AppControlMetrics.dialogContentInset,
    ),
  });

  final String title;
  final Widget content;
  final IconData? icon;
  final Color? accentColor;
  final Widget? trailing;
  final Widget? actions;
  final bool scrollable;
  final EdgeInsetsGeometry contentPadding;

  @override
  State<AppDialog> createState() => _AppDialogState();
}

class _AppDialogState extends State<AppDialog> {
  final GlobalKey _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final resolvedAccentColor = widget.accentColor ?? cs.primary;
    const horizontalPadding = EdgeInsets.symmetric(
      horizontal: AppControlMetrics.dialogContentInset,
    );

    final header = Padding(
      padding: horizontalPadding,
      child: widget.icon != null
          ? AppEditPanelHeader(
              icon: widget.icon,
              title: widget.title,
              accentColor: resolvedAccentColor,
              trailing: widget.trailing,
            )
          : Row(
              children: [
                Expanded(
                  child: Text(
                    widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: theme.platform == TargetPlatform.windows
                          ? FontWeight.w600
                          : FontWeight.w700,
                    ),
                  ),
                ),
                if (widget.trailing != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  widget.trailing!,
                ],
              ],
            ),
    );
    // Preserve state and input focus when dynamic IME insets cross the compact
    // layout threshold while this dialog is open.
    final keyedContent = KeyedSubtree(key: _contentKey, child: widget.content);

    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: widget.title,
      child: AppModalSurface(
        surfaceKey: const ValueKey('app_dialog_surface'),
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          removeBottom: true,
          removeLeft: true,
          removeRight: true,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // On very short viewports (e.g. landscape mobile with IME),
              // scroll header, body, and actions together so nothing overflows.
              // Keep a bounded minimum layout height for non-scrollable bodies
              // that host Flexible/Expanded descendants (such as pickers).
              if (constraints.hasBoundedHeight && constraints.maxHeight < 220) {
                return Material(
                  type: MaterialType.transparency,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppControlMetrics.dialogContentInset,
                    ),
                    child: widget.scrollable
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              header,
                              const SizedBox(
                                height: AppControlMetrics.dialogSectionGap,
                              ),
                              Padding(
                                padding: widget.contentPadding,
                                child: keyedContent,
                              ),
                              if (widget.actions != null) ...[
                                const SizedBox(
                                  height: AppControlMetrics.dialogSectionGap,
                                ),
                                Padding(
                                  padding: horizontalPadding,
                                  child: widget.actions!,
                                ),
                              ],
                            ],
                          )
                        : ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 220),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                header,
                                const SizedBox(
                                  height: AppControlMetrics.dialogSectionGap,
                                ),
                                Flexible(
                                  child: Padding(
                                    padding: widget.contentPadding,
                                    child: keyedContent,
                                  ),
                                ),
                                if (widget.actions != null) ...[
                                  const SizedBox(
                                    height: AppControlMetrics.dialogSectionGap,
                                  ),
                                  Padding(
                                    padding: horizontalPadding,
                                    child: widget.actions!,
                                  ),
                                ],
                              ],
                            ),
                          ),
                  ).withWindowsSmoothScroll(),
                );
              }
              return Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: AppControlMetrics.dialogContentInset,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    header,
                    const SizedBox(height: AppControlMetrics.dialogSectionGap),
                    Flexible(
                      // Paint row ink above the dialog surface, clipped so
                      // scrolled items cannot bleed highlight over the header.
                      child: ClipRect(
                        child: Material(
                          type: MaterialType.transparency,
                          child: widget.scrollable
                              ? SingleChildScrollView(
                                  padding: widget.contentPadding,
                                  child: keyedContent,
                                ).withWindowsSmoothScroll()
                              : Padding(
                                  padding: widget.contentPadding,
                                  child: keyedContent,
                                ),
                        ),
                      ),
                    ),
                    if (widget.actions != null) ...[
                      const SizedBox(
                        height: AppControlMetrics.dialogSectionGap,
                      ),
                      Padding(
                        padding: horizontalPadding,
                        child: widget.actions!,
                      ),
                    ],
                  ],
                ),
              );
            },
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
    this.trailing,
    this.maxLines = 2,
  }) : assert(icon != null || iconWidget != null);

  final Key? iconKey;
  final IconData? icon;
  final Widget? iconWidget;
  final String title;
  final String? subtitle;
  final Color? accentColor;
  final Color? titleColor;
  final Widget? trailing;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final accent = accentColor ?? cs.primary;
    final subtitleText = subtitle;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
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
                    fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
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
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.sm),
            trailing!,
          ],
        ],
      ),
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
                  const SizedBox(height: AppControlMetrics.dialogSectionGap),
              ],
            ],
          )
        : SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xxs,
              children: children,
            ),
          );
    final leading = this.leading;
    return AppModalActionStyleScope(
      child: leading == null
          ? actions
          : Row(
              spacing: AppSpacing.xs,
              children: [
                leading,
                Expanded(child: actions),
              ],
            ),
    );
  }
}

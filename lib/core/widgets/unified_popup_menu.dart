import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../ui/ui_interaction_coordinator.dart';
import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_buttons.dart'
    show appCompactIconButtonStyle, appHoverTint, appPressedTint;
import 'app_dialog.dart';
import 'app_entry_ink_well.dart';
import 'app_feedback.dart';
import 'app_glass_surface.dart';
import 'app_tap_highlight.dart' show kAppQuickTapFeedback;
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'marquee_text.dart' show MarqueePauseScope;
import 'mobile_overlay_inset.dart';
import 'windows_smooth_scroll_controller.dart';

const _contextMenuScale = 0.75;
const _textSelectionMenuWidth = 236.0 * _contextMenuScale;

// Report the painted size to the anchor delegate so edge placement and hit
// testing use the same bounds, including when a long menu needs to scroll.
class _ContextMenuSize extends SingleChildRenderObjectWidget {
  const _ContextMenuSize({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderContextMenuSize();
}

class _RenderContextMenuSize extends RenderTransform {
  _RenderContextMenuSize()
    : super(
        transform: Matrix4.diagonal3Values(
          _contextMenuScale,
          _contextMenuScale,
          1,
        ),
      );

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    child!.getDryLayout(constraints / _contextMenuScale) * _contextMenuScale,
  );

  @override
  void performLayout() {
    child!.layout(constraints / _contextMenuScale, parentUsesSize: true);
    size = constraints.constrain(child!.size * _contextMenuScale);
  }
}

const _windowsMenuBackdropCurve = Curves.easeInOut;

class _AnchoredMenuScale extends SingleChildRenderObjectWidget {
  const _AnchoredMenuScale({
    required this.scale,
    required this.anchorInMenu,
    required super.child,
  });

  final Animation<double> scale;
  final Offset Function(Size) anchorInMenu;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAnchoredMenuScale(scale, anchorInMenu);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAnchoredMenuScale renderObject,
  ) {
    renderObject.update(scale, anchorInMenu);
  }
}

class _RenderAnchoredMenuScale extends RenderTransform {
  _RenderAnchoredMenuScale(this._scale, this._anchorInMenu)
    : super(transform: Matrix4.identity());

  Animation<double> _scale;
  Offset Function(Size) _anchorInMenu;

  void update(Animation<double> scale, Offset Function(Size) anchorInMenu) {
    if (scale != _scale) {
      if (attached) _scale.removeListener(_updateTransform);
      _scale = scale;
      if (attached) _scale.addListener(_updateTransform);
    }
    _anchorInMenu = anchorInMenu;
    if (hasSize) _updateTransform();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scale.addListener(_updateTransform);
  }

  @override
  void detach() {
    _scale.removeListener(_updateTransform);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    _updateTransform();
  }

  void _updateTransform() {
    if (!hasSize) return;
    final anchor = _anchorInMenu(size);
    final pivot = Offset(
      anchor.dx.clamp(0, size.width),
      anchor.dy.clamp(0, size.height),
    );
    // The layout already uses the resting size. Only the animation moves its pivot.
    final animationScale = _scale.value;
    final offset = pivot * (1 - animationScale);
    transform = Matrix4.diagonal3Values(animationScale, animationScale, 1)
      ..setTranslationRaw(offset.dx, offset.dy, 0);
  }
}

List<UnifiedMenuEntry<T>> availableMenuEntries<T>(
  Iterable<UnifiedMenuEntry<T>> entries,
) {
  final visible = <UnifiedMenuEntry<T>>[];
  var divider = false;
  for (final entry in entries) {
    if (entry.divider) {
      divider = visible.isNotEmpty;
    } else if (entry.enabled && entry.value != null) {
      final previous = visible.lastOrNull?.group;
      if (divider ||
          (previous != null &&
              entry.group != null &&
              previous != entry.group)) {
        visible.add(const UnifiedMenuEntry.divider());
      }
      visible.add(entry);
      divider = false;
    }
  }
  return visible;
}

/// Tracks open transient popup overlays (menus and dock control panels) so
/// Escape always dismisses the topmost transient layer before exiting selection
/// mode or navigating back.
abstract final class AppTransientOverlayState {
  static final ValueNotifier<int> openMenuCount = ValueNotifier<int>(0);
  static final ValueNotifier<int> openDockPanelCount = ValueNotifier<int>(0);

  static bool get hasOpenMenu => openMenuCount.value > 0;
  static bool get hasOpenDockPanel => openDockPanelCount.value > 0;
  static bool get hasOpenOverlay => hasOpenMenu || hasOpenDockPanel;
}

/// Returns true only when no popup menu, dock hover panel, dialog, or route
/// above [context] should consume Escape first.
bool shouldHandleSelectionEscape(BuildContext context, {bool active = true}) {
  if (!active || AppTransientOverlayState.hasOpenOverlay) return false;
  final route = ModalRoute.of(context);
  if (route?.isCurrent == false) return false;
  final ownNav = Navigator.maybeOf(context);
  final rootNav = Navigator.maybeOf(context, rootNavigator: true);
  if (rootNav != null && !identical(rootNav, ownNav) && rootNav.canPop()) {
    return false;
  }
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext != null) {
    final focusRoute = ModalRoute.of(focusContext);
    if (focusRoute != null && focusRoute is! PageRoute<dynamic>) {
      return false;
    }
  }
  return true;
}

class UnifiedMenuEntry<T> {
  const UnifiedMenuEntry.action({
    required this.value,
    this.group,
    this.icon,
    this.iconWidget,
    required this.label,
    this.trailing,
    this.trailingValue,
    this.trailingTooltip,
    this.destructive = false,
    this.enabled = true,
    this.selected,
  }) : divider = false;

  const UnifiedMenuEntry.divider()
    : group = null,
      value = null,
      icon = null,
      iconWidget = null,
      label = '',
      trailing = null,
      trailingValue = null,
      trailingTooltip = null,
      destructive = false,
      enabled = false,
      selected = null,
      divider = true;

  final Enum? group;
  final T? value;
  final IconData? icon;
  final Widget? iconWidget;
  final String label;
  final Widget? trailing;
  final T? trailingValue;
  final String? trailingTooltip;
  final bool destructive;
  final bool enabled;
  final bool? selected;
  final bool divider;
}

class UnifiedPopupMenuButton<T> extends StatefulWidget {
  const UnifiedPopupMenuButton({
    super.key,
    this.icon,
    this.iconWidget,
    this.triggerBuilder,
    required this.tooltip,
    required this.entries,
    required this.onSelected,
    this.onTrailingSelected,
    this.onOpened,
    this.openBelow = false,
    this.keepOpenValue,
    this.iconSize = 22,
    this.iconColor,
    this.enabled = true,
    this.selectAfterDismiss = true,
    this.padding,
    this.constraints,
  }) : assert(icon != null || iconWidget != null || triggerBuilder != null);

  final IconData? icon;
  final Widget? iconWidget;
  final Widget Function(BuildContext context, VoidCallback? onPressed)?
  triggerBuilder;
  final String tooltip;
  final List<UnifiedMenuEntry<T>> entries;
  final ValueChanged<T> onSelected;
  final ValueChanged<T>? onTrailingSelected;
  final VoidCallback? onOpened;
  final bool openBelow;
  final T? keepOpenValue;
  final double iconSize;
  final Color? iconColor;
  final bool enabled;
  final bool selectAfterDismiss;
  final EdgeInsetsGeometry? padding;
  final BoxConstraints? constraints;

  @override
  State<UnifiedPopupMenuButton<T>> createState() =>
      _UnifiedPopupMenuButtonState<T>();
}

class _UnifiedPopupMenuButtonState<T> extends State<UnifiedPopupMenuButton<T>>
    with SingleTickerProviderStateMixin {
  OverlayEntry? _entry;
  Future<void>? _closing;
  AnimationController? _controller;
  final Object _interactionSource = Object();
  ValueNotifier<VoidCallback?>? _menuDismiss;
  VoidCallback? _dismissCallback;
  VoidCallback? _stopTrackingHover;

  AnimationController _ensureController() =>
      _controller ??= AnimationController(
        vsync: this,
        duration: AppInteractionEffects.of(context).menuEnterDuration,
        reverseDuration: AppInteractionEffects.of(context).menuExitDuration,
      )..addStatusListener(_handleAnimationStatus);

  void _handleAnimationStatus(AnimationStatus status) {
    final interaction = UiInteractionCoordinator.instance;
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.reverse) {
      interaction.beginInteraction(
        _interactionSource,
        deferVisualUpdates: true,
      );
    } else {
      interaction.endInteraction(_interactionSource);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entry == null) return;
    if (!TickerMode.valuesOf(context).enabled) {
      unawaited(_removeOverlay(immediate: true));
    } else if (MediaQuery.disableAnimationsOf(context)) {
      if (_closing != null) {
        unawaited(_removeOverlay(immediate: true));
      } else {
        UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
        // Its transitions live in a separate overlay subtree, which cannot
        // rebuild while the launching button updates dependencies.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _entry != null && _closing == null) {
            _controller?.value = 1;
          }
        });
      }
    }
  }

  @override
  void didUpdateWidget(covariant UnifiedPopupMenuButton<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      unawaited(_removeOverlay(immediate: true));
    } else if (_entry != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _entry?.markNeedsBuild();
      });
    }
  }

  @override
  void dispose() {
    _removeOverlay(immediate: true);
    UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (!widget.enabled || !TickerMode.valuesOf(context).enabled) return;
    if (_entry != null) {
      await _removeOverlay();
      return;
    }
    _showOverlay();
  }

  void _showOverlay() {
    final box = context.findRenderObject() as RenderBox?;
    final menuOverlay =
        MobileOverlayInset.menuOverlayOf(context) ??
        Overlay.of(context, rootOverlay: true);
    final menuBox = menuOverlay.context.findRenderObject() as RenderBox?;
    if (box == null || menuBox == null) return;

    final anchorOffset = box.localToGlobal(Offset.zero, ancestor: menuBox);
    final anchorRect = anchorOffset & box.size;
    if (menuBox.size.width <= 20) return;
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final (overlay, menuInsets) = _fullWindowMenuOverlay(context, menuOverlay);
    final themes = overlay == menuOverlay
        ? null
        : InheritedTheme.capture(from: context, to: null);

    final controller = _ensureController();
    var hoverEnabled = false;
    final entry = OverlayEntry(
      builder: (_) {
        final menu = _UnifiedPopupOverlay<T>(
          animation: controller,
          anchorRect: anchorRect,
          openBelow: widget.openBelow,
          menuInsets: menuInsets,
          entries: widget.entries,
          isWindows: isWindows,
          hoverEnabled: hoverEnabled,
          onDismiss: _removeOverlay,
          onSelected: (value) async {
            if (_closing != null) return;
            if (value == widget.keepOpenValue) {
              widget.onSelected(value);
              return;
            }
            if (widget.selectAfterDismiss) {
              await _removeOverlay();
              if (mounted) widget.onSelected(value);
              return;
            }
            unawaited(_removeOverlay());
            if (mounted) widget.onSelected(value);
          },
          onTrailingSelected: (value) async {
            if (_closing != null) return;
            await _removeOverlay();
            if (mounted) widget.onTrailingSelected?.call(value);
          },
        );
        return themes?.wrap(menu) ?? menu;
      },
    );
    _entry = entry;
    _stopTrackingHover = _enableMenuHoverOnMovement(() {
      hoverEnabled = true;
      entry.markNeedsBuild();
    });
    UiInteractionCoordinator.instance.beginInteraction(
      _interactionSource,
      deferVisualUpdates: true,
    );
    _menuDismiss = MobileOverlayInset.menuDismissOf(context);
    _menuDismiss?.value?.call();
    _dismissCallback = () => unawaited(_removeOverlay());
    _menuDismiss?.value = _dismissCallback;
    AppTransientOverlayState.openMenuCount.value++;
    overlay.insert(entry);
    widget.onOpened?.call();
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) {
      controller.value = 1;
      UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
    } else {
      controller.forward(from: 0);
    }
  }

  Future<void> _removeOverlay({bool immediate = false}) {
    final entry = _entry;
    if (entry == null) return Future.value();
    final reduceMotion =
        !immediate && (MediaQuery.maybeOf(context)?.disableAnimations ?? false);
    if (immediate || reduceMotion) {
      _controller?.stop();
      _closing = null;
      _detachOverlay(entry);
      UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
      return Future.value();
    }
    return _closing ??= _animateRemoval(entry);
  }

  Future<void> _animateRemoval(OverlayEntry entry) async {
    try {
      await _controller?.reverse().orCancel;
    } on TickerCanceled {
      // Unmounting also removes the entry while reverse is in progress.
    } finally {
      if (identical(_entry, entry)) {
        _detachOverlay(entry);
        _closing = null;
      }
    }
  }

  void _detachOverlay(OverlayEntry entry) {
    if (!identical(_entry, entry)) return;
    _stopTrackingHover?.call();
    _stopTrackingHover = null;
    if (identical(_menuDismiss?.value, _dismissCallback)) {
      _menuDismiss?.value = null;
    }
    _menuDismiss = null;
    _dismissCallback = null;
    _entry = null;
    AppTransientOverlayState.openMenuCount.value = math.max(
      0,
      AppTransientOverlayState.openMenuCount.value - 1,
    );
    entry.remove();
    entry.dispose();
    // Matches showDockAwareMenu: release immediately when the menu is gone so
    // selected actions are not delayed by an extra coordinator idleDelay tail.
    UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
  }

  @override
  Widget build(BuildContext context) {
    final triggerBuilder = widget.triggerBuilder;
    if (triggerBuilder != null) {
      return triggerBuilder(context, widget.enabled ? _toggle : null);
    }
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: IconButton(
        tooltip: widget.tooltip,
        onPressed: widget.enabled ? _toggle : null,
        iconSize: widget.iconSize,
        color: widget.iconColor,
        icon: widget.iconWidget ?? Icon(widget.icon, size: widget.iconSize),
        padding: widget.padding,
        constraints: widget.constraints,
      ),
    );
  }
}

class _UnifiedPopupOverlay<T> extends StatefulWidget {
  const _UnifiedPopupOverlay({
    required this.animation,
    required this.anchorRect,
    required this.entries,
    required this.hoverEnabled,
    required this.isWindows,
    required this.onDismiss,
    required this.onSelected,
    this.backdropClipper,
    this.menuInsets = EdgeInsets.zero,
    this.pointerAnchored = false,
    this.contextMenu = false,
    this.openBelow = false,
    this.onTrailingSelected,
    this.compact = false,
  });

  final Animation<double> animation;
  final Rect anchorRect;
  final List<UnifiedMenuEntry<T>> entries;
  final CustomClipper<Path>? backdropClipper;
  final EdgeInsets menuInsets;
  final bool hoverEnabled;
  final bool isWindows;
  final bool pointerAnchored;
  final bool contextMenu;
  final bool openBelow;
  final bool compact;
  final Future<void> Function() onDismiss;
  final ValueChanged<T> onSelected;
  final ValueChanged<T>? onTrailingSelected;

  @override
  State<_UnifiedPopupOverlay<T>> createState() =>
      _UnifiedPopupOverlayState<T>();
}

class _UnifiedPopupOverlayState<T> extends State<_UnifiedPopupOverlay<T>> {
  final _focusScope = FocusScopeNode();
  final ValueNotifier<bool> _reversing = ValueNotifier<bool>(false);
  late CurvedAnimation _curved;
  CurvedAnimation? _scaleCurved;
  late Animation<double> _scale;
  late Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _reversing.value = widget.animation.status == AnimationStatus.reverse;
    _bindAnimation();
    widget.animation.addStatusListener(_handleAnimationStatus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.animation.status == AnimationStatus.reverse) {
        return;
      }
      _focusScope.requestFocus();
    });
  }

  void _handleAnimationStatus(AnimationStatus status) {
    final reversing = status == AnimationStatus.reverse;
    if (_reversing.value != reversing) {
      _reversing.value = reversing;
    }
  }

  void _bindAnimation() {
    final effects = AppInteractionEffects.forPlatform(
      widget.isWindows ? TargetPlatform.windows : TargetPlatform.android,
    );
    _curved = CurvedAnimation(
      parent: widget.animation,
      curve: effects.overlayCurve,
      reverseCurve: effects.menuReverseCurve,
    );
    _scaleCurved = effects.animateDecorativeScale
        ? CurvedAnimation(
            parent: widget.animation,
            curve: effects.menuScaleCurve(
              pointerAnchored: widget.pointerAnchored,
            ),
            reverseCurve: effects.menuReverseCurve,
          )
        : null;
    _scale = effects.animateDecorativeScale
        ? _scaleCurved!.drive(Tween(begin: effects.menuBeginScale, end: 1.0))
        : kAlwaysCompleteAnimation;
    _slide = !effects.animateDecorativeScale || widget.pointerAnchored
        ? const AlwaysStoppedAnimation(Offset.zero)
        : _curved.drive(
            Tween(begin: const Offset(0, -0.025), end: Offset.zero),
          );
  }

  @override
  void didUpdateWidget(covariant _UnifiedPopupOverlay<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation ||
        oldWidget.isWindows != widget.isWindows) {
      oldWidget.animation.removeStatusListener(_handleAnimationStatus);
      _curved.dispose();
      _scaleCurved?.dispose();
      _bindAnimation();
      _reversing.value = widget.animation.status == AnimationStatus.reverse;
      widget.animation.addStatusListener(_handleAnimationStatus);
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_handleAnimationStatus);
    _reversing.dispose();
    _curved.dispose();
    _scaleCurved?.dispose();
    _focusScope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final effects = AppInteractionEffects.forPlatform(
      widget.isWindows ? TargetPlatform.windows : TargetPlatform.android,
    );
    final backgroundReverseCurve = effects.menuBackdropReverseCurve;
    Widget background = AppModalBackground(
      animation: widget.animation,
      curve: effects.menuBackdropCurve,
      reverseCurve: backgroundReverseCurve,
      blurReverseCurve: backgroundReverseCurve,
    );
    if (widget.backdropClipper case final clipper?) {
      background = ClipPath(clipper: clipper, child: background);
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onDismiss,
      },
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
          SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
        },
        child: FocusScope(
          node: _focusScope,
          child: Material(
            type: MaterialType.transparency,
            child: Stack(
              fit: StackFit.expand,
              children: [
                IgnorePointer(child: background),
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onDismiss,
                    onSecondaryTapDown: (_) => widget.onDismiss(),
                  ),
                ),
                Padding(
                  // Leave room to dismiss compact menus from the right edge.
                  padding:
                      widget.menuInsets +
                      EdgeInsets.only(right: widget.compact ? 18 : 0),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = constraints.biggest;
                      final layout = _PopupMenuPositionDelegate(
                        horizontalInset: widget.compact ? 6 : 10,
                        preferredLeft: widget.pointerAnchored
                            ? widget.anchorRect.left
                            : null,
                        preferredRight: widget.anchorRect.right,
                        preferredTop: widget.openBelow
                            ? widget.anchorRect.bottom + 4
                            : widget.anchorRect.top,
                        preferredBottom: widget.openBelow
                            ? widget.anchorRect.top - 4
                            : null,
                        avoidRect: widget.pointerAnchored
                            ? widget.anchorRect
                            : null,
                      );
                      return CustomSingleChildLayout(
                        delegate: layout,
                        // Keep the fade's hit bounds inside the animated transforms.
                        child: SlideTransition(
                          position: _slide,
                          child: _AnchoredMenuScale(
                            anchorInMenu: (menuSize) =>
                                widget.anchorRect.center -
                                layout.getPositionForChild(size, menuSize),
                            scale: _scale,
                            child: ValueListenableBuilder<bool>(
                              valueListenable: _reversing,
                              child: _UnifiedPopupMenuCard<T>(
                                entries: widget.entries,
                                fitContent: true,
                                contextMenu: widget.contextMenu,
                                compact: widget.compact,
                                suppressHover: !widget.hoverEnabled,
                                appearance: _curved,
                                onSelected: widget.onSelected,
                                onTrailingSelected: widget.onTrailingSelected,
                              ),
                              builder: (context, reversing, child) =>
                                  ExcludeFocus(
                                    excluding: reversing,
                                    child: ExcludeSemantics(
                                      excluding: reversing,
                                      child: IgnorePointer(
                                        ignoring: reversing,
                                        child: child,
                                      ),
                                    ),
                                  ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PopupMenuPositionDelegate extends SingleChildLayoutDelegate {
  const _PopupMenuPositionDelegate({
    required this.preferredRight,
    required this.preferredTop,
    this.preferredLeft,
    this.preferredBottom,
    this.menuWidth,
    this.avoidRect,
    this.horizontalInset = 10,
  });

  final double preferredRight;
  final double preferredTop;
  final double? preferredLeft;
  final double? preferredBottom;
  final double? menuWidth;
  final Rect? avoidRect;
  final double horizontalInset;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final availableWidth = math.max(
      0.0,
      constraints.maxWidth - 2 * horizontalInset,
    );
    final fixedWidth = menuWidth;
    final maxWidth = fixedWidth == null
        ? availableWidth
        : math.min(fixedWidth, availableWidth);
    final maxHeight = math.max(0.0, constraints.maxHeight - 16.0);
    return BoxConstraints(
      minWidth: fixedWidth == null ? 0 : maxWidth,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxLeft = math.max(
      horizontalInset,
      size.width - childSize.width - horizontalInset,
    );
    final maxTop = math.max(8.0, size.height - childSize.height - 8.0);
    final item = avoidRect;
    if (item != null && !item.isEmpty) {
      // Keep element actions outside the source. Side corners also work when
      // a tall item leaves too little space above and below it.
      final candidates = [
        Offset(item.left, item.bottom + 4),
        Offset(item.right - childSize.width, item.bottom + 4),
        Offset(item.left, item.top - childSize.height - 4),
        Offset(item.right - childSize.width, item.top - childSize.height - 4),
        Offset(item.right + 4, item.top),
        Offset(item.right + 4, item.bottom - childSize.height),
        Offset(item.left - childSize.width - 4, item.top),
        Offset(item.left - childSize.width - 4, item.bottom - childSize.height),
      ];
      var bestPosition = Offset.zero;
      var leastOverlap = double.infinity;
      var leastShift = double.infinity;
      for (final candidate in candidates) {
        final position = Offset(
          candidate.dx.clamp(horizontalInset, maxLeft),
          candidate.dy.clamp(8.0, maxTop),
        );
        final intersection = (position & childSize).intersect(item);
        final overlap = intersection.isEmpty
            ? 0.0
            : intersection.width * intersection.height;
        final shift = (position - candidate).distanceSquared;
        if (overlap < leastOverlap ||
            (overlap == leastOverlap && shift < leastShift)) {
          bestPosition = position;
          leastOverlap = overlap;
          leastShift = shift;
        }
      }
      return bestPosition;
    }
    final double desiredLeft;
    if (preferredLeft != null) {
      final fitsRight =
          preferredLeft! + childSize.width <= size.width - horizontalInset;
      desiredLeft = fitsRight
          ? preferredLeft!
          : preferredRight - childSize.width;
    } else {
      desiredLeft = preferredRight - childSize.width;
    }
    final resolvedLeft = desiredLeft.clamp(horizontalInset, maxLeft);
    final desiredTop = preferredTop > maxTop && preferredBottom != null
        ? preferredBottom! - childSize.height
        : preferredTop;
    final resolvedTop = desiredTop.clamp(8.0, maxTop);
    return Offset(resolvedLeft, resolvedTop);
  }

  @override
  bool shouldRelayout(covariant _PopupMenuPositionDelegate oldDelegate) {
    return preferredLeft != oldDelegate.preferredLeft ||
        preferredRight != oldDelegate.preferredRight ||
        preferredTop != oldDelegate.preferredTop ||
        preferredBottom != oldDelegate.preferredBottom ||
        menuWidth != oldDelegate.menuWidth ||
        horizontalInset != oldDelegate.horizontalInset ||
        avoidRect != oldDelegate.avoidRect;
  }
}

class _UnifiedPopupMenuCard<T> extends StatelessWidget {
  const _UnifiedPopupMenuCard({
    required this.entries,
    required this.fitContent,
    this.contextMenu = false,
    required this.onSelected,
    this.compact = false,
    this.onTrailingSelected,
    this.suppressHover = false,
    this.appearance,
  });

  final bool fitContent;
  final bool contextMenu;
  final bool compact;
  final bool suppressHover;
  final List<UnifiedMenuEntry<T>> entries;
  final ValueChanged<T> onSelected;
  final ValueChanged<T>? onTrailingSelected;
  final Animation<double>? appearance;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tokens = AppDesignTokens.of(context);
    final background = appFloatingSurfaceColor(cs);
    final borderRadius = BorderRadius.circular(tokens.radiusSection);
    final reserveIconSpace =
        fitContent &&
        entries.any((entry) => entry.icon != null || entry.iconWidget != null);
    final applyGlass =
        tokens.barGlassEnabled && !AppSolidSurfaceScope.isActiveOf(context);
    final useLazyRows = compact && entries.length > 8;

    Widget buildRow(UnifiedMenuEntry<T> entry) => _UnifiedPopupMenuRow<T>(
      entry: entry,
      compact: compact,
      reserveIconSpace: reserveIconSpace,
      suppressHover: suppressHover,
      onSelected: onSelected,
      onTrailingSelected: onTrailingSelected,
    );

    const outerPadding = EdgeInsets.all(AppControlMetrics.menuOuterInset);
    final scrollable =
        (useLazyRows
                ? ListView.builder(
                    padding: outerPadding,
                    shrinkWrap: true,
                    itemCount: entries.length,
                    itemBuilder: (_, index) => buildRow(entries[index]),
                  )
                : SingleChildScrollView(
                    padding: outerPadding,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: entries.map(buildRow).toList(),
                    ),
                  ))
            .withWindowsSmoothScroll();
    final content = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        border: Border.all(
          color: appOverlayBorderColor(cs, tokens, elevated: true),
        ),
      ),
      child: ScrollConfiguration(
        // Page overscroll effects would stretch the menu's hit bounds.
        behavior: ScrollConfiguration.of(context).copyWith(
          overscroll: false,
          scrollbars: compact ? false : null,
          physics: const ClampingScrollPhysics(),
        ),
        child: compact
            ? _CompactVerticalEdgeFade(child: scrollable)
            : scrollable,
      ),
    );

    final shadow = BoxDecoration(
      borderRadius: borderRadius,
      boxShadow: [
        BoxShadow(
          color: cs.shadow.withValues(alpha: isDark ? 0.34 : 0.14),
          blurRadius: 24,
          spreadRadius: -4,
          offset: const Offset(0, 10),
        ),
        BoxShadow(
          color: cs.shadow.withValues(alpha: isDark ? 0.18 : 0.06),
          blurRadius: 6,
          offset: const Offset(0, 2),
        ),
      ],
    );
    Widget glass(double opacity, Widget foreground) => AppGlassSurface(
      enabled: tokens.barGlassEnabled,
      blurSigma: 10,
      blurProgress: opacity,
      backgroundColor: background.withValues(alpha: background.a * opacity),
      borderRadius: borderRadius,
      child: foreground,
    );
    final animation = appearance;
    final Widget card;
    if (animation == null || !applyGlass) {
      final surface = DecoratedBox(
        decoration: shadow,
        child: glass(1, content),
      );
      card = animation == null
          ? surface
          : AppFadeTransition(opacity: animation, child: surface);
    } else {
      // Keep the animated shadow off the glass's backdrop layer, so changing
      // the fade can reuse the shadow's painting without isolating the blur.
      card = Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: AppFadeTransition(
              opacity: animation,
              child: RepaintBoundary(child: DecoratedBox(decoration: shadow)),
            ),
          ),
          AnimatedBuilder(
            animation: animation,
            child: AppFadeTransition(opacity: animation, child: content),
            builder: (_, child) =>
                glass(animation.value.clamp(0.0, 1.0), child!),
          ),
        ],
      );
    }
    Widget menu = card;
    if (fitContent) {
      menu = useLazyRows
          ? SizedBox(width: double.infinity, child: card)
          : IntrinsicWidth(child: card);
    }
    return contextMenu ? _ContextMenuSize(child: menu) : menu;
  }
}

class _CompactVerticalEdgeFade extends StatefulWidget {
  const _CompactVerticalEdgeFade({required this.child});

  final Widget child;

  @override
  State<_CompactVerticalEdgeFade> createState() =>
      _CompactVerticalEdgeFadeState();
}

class _CompactVerticalEdgeFadeState extends State<_CompactVerticalEdgeFade> {
  static const double _fadeExtent = 12.0;

  bool _fadeTop = false;
  bool _fadeBottom = false;

  bool _updateMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return false;
    final nextTop = metrics.extentBefore > 0.5;
    final nextBottom = metrics.extentAfter > 0.5;
    if (nextTop != _fadeTop || nextBottom != _fadeBottom) {
      setState(() {
        _fadeTop = nextTop;
        _fadeBottom = nextBottom;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final content = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) => _updateMetrics(notification.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) => _updateMetrics(notification.metrics),
        child: widget.child,
      ),
    );
    return _VerticalEdgeMask(
      enabled: _fadeTop || _fadeBottom,
      fadeTop: _fadeTop,
      fadeBottom: _fadeBottom,
      fadeExtent: _fadeExtent,
      child: content,
    );
  }
}

// Keep the menu scrollable's element and scroll offset intact when overflow
// changes, and cache the vertical edge shader across scroll ticks.
class _VerticalEdgeMask extends SingleChildRenderObjectWidget {
  const _VerticalEdgeMask({
    required this.enabled,
    required this.fadeTop,
    required this.fadeBottom,
    required this.fadeExtent,
    required super.child,
  });

  final bool enabled;
  final bool fadeTop;
  final bool fadeBottom;
  final double fadeExtent;

  @override
  _RenderVerticalEdgeMask createRenderObject(BuildContext context) =>
      _RenderVerticalEdgeMask(
        enabled: enabled,
        fadeTop: fadeTop,
        fadeBottom: fadeBottom,
        fadeExtent: fadeExtent,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderVerticalEdgeMask renderObject,
  ) {
    renderObject.updateMask(
      enabled: enabled,
      fadeTop: fadeTop,
      fadeBottom: fadeBottom,
      fadeExtent: fadeExtent,
    );
  }
}

class _RenderVerticalEdgeMask extends RenderProxyBox {
  _RenderVerticalEdgeMask({
    required bool enabled,
    required bool fadeTop,
    required bool fadeBottom,
    required double fadeExtent,
  }) : _enabled = enabled,
       _fadeTop = fadeTop,
       _fadeBottom = fadeBottom,
       _fadeExtent = fadeExtent;

  bool _enabled;
  bool _fadeTop;
  bool _fadeBottom;
  double _fadeExtent;
  Shader? _cachedShader;
  Size? _cachedSize;

  void updateMask({
    required bool enabled,
    required bool fadeTop,
    required bool fadeBottom,
    required double fadeExtent,
  }) {
    final enabledChanged = _enabled != enabled;
    final maskChanged =
        _fadeTop != fadeTop ||
        _fadeBottom != fadeBottom ||
        _fadeExtent != fadeExtent;
    if (!enabledChanged && !maskChanged) return;
    _enabled = enabled;
    _fadeTop = fadeTop;
    _fadeBottom = fadeBottom;
    _fadeExtent = fadeExtent;
    if (maskChanged) {
      _cachedShader = null;
    }
    if (enabledChanged) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _enabled;

  @override
  void paint(PaintingContext context, Offset offset) {
    final content = child;
    if (!_enabled || content == null) {
      layer = null;
      if (content != null) context.paintChild(content, offset);
      return;
    }
    if (_cachedShader == null || _cachedSize != size) {
      final bounds = Offset.zero & size;
      final height = bounds.height;
      if (height <= 0) {
        _cachedShader = const LinearGradient(
          colors: [Colors.white, Colors.white],
        ).createShader(bounds);
      } else {
        final topStop = _fadeTop
            ? (_fadeExtent / height).clamp(0.0, 0.35)
            : 0.0;
        final bottomStop = _fadeBottom
            ? (1.0 - (_fadeExtent / height).clamp(0.0, 0.35))
            : 1.0;
        _cachedShader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            _fadeTop ? Colors.transparent : Colors.white,
            Colors.white,
            Colors.white,
            _fadeBottom ? Colors.transparent : Colors.white,
          ],
          stops: [0.0, topStop, bottomStop, 1.0],
        ).createShader(bounds);
      }
      _cachedSize = size;
    }
    layer ??= ShaderMaskLayer();
    (layer! as ShaderMaskLayer)
      ..shader = _cachedShader
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(layer!, (context, offset) {
      context.paintChild(content, offset);
    }, offset);
  }
}

class _UnifiedPopupMenuRow<T> extends StatelessWidget {
  const _UnifiedPopupMenuRow({
    required this.entry,
    required this.suppressHover,
    required this.reserveIconSpace,
    required this.onSelected,
    required this.compact,
    this.onTrailingSelected,
  });

  final bool reserveIconSpace;
  final bool compact;
  final UnifiedMenuEntry<T> entry;
  final bool suppressHover;
  final ValueChanged<T> onSelected;
  final ValueChanged<T>? onTrailingSelected;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (entry.divider) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Divider(
          height: 1,
          thickness: 1,
          color: cs.outlineVariant.withValues(alpha: 0.56),
        ),
      );
    }

    final value = entry.value;
    final row = Material(
      color: Colors.transparent,
      child: AppEntryInkWell(
        hoverColor: suppressHover ? Colors.transparent : null,
        // InkHighlight locks its alpha tween on creation, so shifting the
        // radius slightly when hover unlocks recreates any invisible highlight
        // while keeping rounded corners for Android touch feedback.
        borderRadius: BorderRadius.circular(
          suppressHover
              ? AppControlMetrics.menuItemRadius - 0.01
              : AppControlMetrics.menuItemRadius,
        ),
        onTap: entry.enabled && value != null
            ? () {
                AppInteractionFeedback.trigger(
                  entry.destructive
                      ? AppInteractionFeedbackType.destructive
                      : AppInteractionFeedbackType.selection,
                );
                onSelected(value);
              }
            : null,
        child: _UnifiedPopupMenuContent(
          entry: entry,
          compact: compact,
          reserveIconSpace: reserveIconSpace,
          onTrailingSelected: onTrailingSelected,
        ),
      ),
    );
    return entry.selected == null
        ? row
        : Semantics(selected: entry.selected, child: row);
  }
}

class _UnifiedPopupMenuContent<T> extends StatelessWidget {
  const _UnifiedPopupMenuContent({
    required this.entry,
    required this.reserveIconSpace,
    required this.compact,
    this.onTrailingSelected,
  });

  final UnifiedMenuEntry<T> entry;
  final bool reserveIconSpace;
  final bool compact;
  final ValueChanged<T>? onTrailingSelected;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final foreground = entry.destructive ? cs.error : cs.onSurface;
    final effectiveColor = entry.enabled
        ? foreground
        : cs.onSurface.withValues(alpha: 0.38);
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final iconSize = isWindows ? 18.0 : 20.0;
    final opticalSize = AppDesignTokens.opticalIconSize(entry.icon, iconSize);
    final icon = entry.iconWidget ?? Icon(entry.icon);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: isWindows ? 36 : 44),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 12,
          vertical: 6,
        ),
        child: Row(
          children: [
            if (reserveIconSpace ||
                entry.icon != null ||
                entry.iconWidget != null) ...[
              IconTheme(
                data: IconThemeData(
                  size: opticalSize,
                  color: effectiveColor,
                ),
                child: reserveIconSpace
                    ? SizedBox.square(
                        dimension: iconSize,
                        child: OverflowBox(
                          minWidth: 0,
                          minHeight: 0,
                          maxWidth: opticalSize,
                          maxHeight: opticalSize,
                          child: icon,
                        ),
                      )
                    : icon,
              ),
              SizedBox(width: compact ? 8 : 12),
            ],
            Expanded(
              child: Text(
                entry.label,
                textAlign: TextAlign.start,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: effectiveColor,
                  fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
                ),
              ),
            ),
            if (entry.trailing != null) ...[
              const SizedBox(width: 10),
              if (entry.trailingValue != null && onTrailingSelected != null)
                IconButton(
                  style: appCompactIconButtonStyle(
                    size: 32,
                    iconSize: AppControlMetrics.buttonIconSize,
                  ),
                  tooltip:
                      entry.trailingTooltip ??
                      MaterialLocalizations.of(context).deleteButtonTooltip,
                  onPressed: () {
                    AppInteractionFeedback.trigger(
                      AppInteractionFeedbackType.confirmation,
                    );
                    onTrailingSelected!(entry.trailingValue as T);
                  },
                  icon: entry.trailing!,
                )
              else
                entry.trailing!,
            ],
          ],
        ),
      ),
    );
  }
}

VoidCallback _enableMenuHoverOnMovement(VoidCallback onMovement) {
  final router = GestureBinding.instance.pointerRouter;
  var tracking = true;

  void handleMovement(PointerEvent event) {
    final isMouseDrag =
        event is PointerMoveEvent && event.kind == PointerDeviceKind.mouse;
    if (event.delta == Offset.zero ||
        (event is! PointerHoverEvent && !isMouseDrag)) {
      return;
    }
    tracking = false;
    router.removeGlobalRoute(handleMovement);
    onMovement();
  }

  // Movement can arrive before layout or while a held mouse button still
  // routes events to the launcher's original hit target.
  router.addGlobalRoute(handleMovement);
  return () {
    if (!tracking) return;
    tracking = false;
    router.removeGlobalRoute(handleMovement);
  };
}

(OverlayState, EdgeInsets) _fullWindowMenuOverlay(
  BuildContext context,
  OverlayState menuOverlay,
) {
  final rootOverlay = Overlay.maybeOf(context, rootOverlay: true);
  final menuBox = menuOverlay.context.findRenderObject();
  final rootBox = rootOverlay?.context.findRenderObject();
  if (rootOverlay == null ||
      rootBox is! RenderBox ||
      !rootBox.hasSize ||
      menuBox is! RenderBox ||
      !menuBox.hasSize ||
      identical(rootBox, menuBox)) {
    return (menuOverlay, EdgeInsets.zero);
  }

  final pane = MatrixUtils.transformRect(
    menuBox.getTransformTo(rootBox),
    Offset.zero & menuBox.size,
  ).intersect(Offset.zero & rootBox.size);
  if (pane.isEmpty || pane.size == rootBox.size) {
    return (menuOverlay, EdgeInsets.zero);
  }

  // Paint above the whole window while keeping the menu in its pane.
  return (
    rootOverlay,
    EdgeInsets.fromLTRB(
      pane.left,
      pane.top,
      rootBox.size.width - pane.right,
      rootBox.size.height - pane.bottom,
    ),
  );
}

typedef MenuHighlightedItem = ({
  BuildContext context,
  ShapeBorder shape,
  double initialOpacity,
  bool secondaryTap,
  ValueChanged<double> onFade,
});

Future<T?> showDockAwareMenu<T>({
  required BuildContext context,
  required RelativeRect position,
  required List<UnifiedMenuEntry<T>> entries,
  bool contextMenu = false,
  Listenable? dismissOn,
  MenuHighlightedItem? highlightedItem,
}) => _showDockAwareMenu(
  context: context,
  position: position,
  entries: entries,
  contextMenu: contextMenu,
  dismissOn: dismissOn,
  highlightedItem: highlightedItem,
);

Future<T?> _showDockAwareMenu<T>({
  required BuildContext context,
  required RelativeRect position,
  required List<UnifiedMenuEntry<T>> entries,
  Listenable? dismissOn,
  bool pointerAnchored = false,
  bool contextMenu = false,
  bool compact = false,
  MenuHighlightedItem? highlightedItem,
  double Function(bool)? onHighlightDismissStart,
  Offset? initialMousePosition,
}) async {
  final menuOverlay =
      MobileOverlayInset.menuOverlayOf(context) ?? Overlay.maybeOf(context);
  if (menuOverlay == null) return null;
  final tickerMode = TickerMode.getValuesNotifier(context);
  if (!tickerMode.value.enabled) return null;

  final (overlayState, menuInsets) = _fullWindowMenuOverlay(
    context,
    menuOverlay,
  );

  final highlightedBox = highlightedItem?.context.findRenderObject();
  final overlayBox = overlayState.context.findRenderObject();
  final backdropClipper =
      highlightedItem != null &&
          highlightedBox is RenderBox &&
          overlayBox is RenderBox
      ? _MenuBackdropClipper(
          highlightedBox,
          overlayBox,
          highlightedItem.shape,
          Directionality.of(highlightedItem.context),
        )
      : null;

  final completer = Completer<T?>();
  final interactionSource = Object();
  final themes = InheritedTheme.capture(from: context, to: null);
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  final hostRoute = readAppRoute(context);
  final menuDismiss = MobileOverlayInset.menuDismissOf(context);
  final menuKey = GlobalKey<_DockMenuOverlayState<T>>();
  var hoverEnabled = false;
  late OverlayEntry entry;

  void removeImmediately() {
    if (completer.isCompleted) return;
    UiInteractionCoordinator.instance.cancelInteraction(interactionSource);
    completer.complete(null);
  }

  void cancelMenu() {
    if (completer.isCompleted) return;
    final state = menuKey.currentState;
    if (state != null) {
      unawaited(state._dismiss(null));
    } else {
      // A cancellation before the first overlay frame has no visible content.
      removeImmediately();
    }
  }

  void cancelWhenHidden() {
    if (!tickerMode.value.enabled) removeImmediately();
  }

  entry = OverlayEntry(
    builder: (_) => _DockMenuOverlay<T>(
      key: menuKey,
      position: position,
      pointerAnchored: pointerAnchored,
      contextMenu: contextMenu || pointerAnchored,
      compact: compact,
      entries: entries,
      themes: themes,
      reducedMotion: reducedMotion,
      interactionSource: interactionSource,
      hoverEnabled: hoverEnabled,
      onResult: (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      externallyManagedDismiss: menuDismiss != null,
      backdropClipper: backdropClipper,
      highlightedBox: highlightedBox is RenderBox ? highlightedBox : null,
      menuInsets: menuInsets,
      highlightedItem: highlightedItem,
      onHighlightDismissStart: onHighlightDismissStart,
      initialMousePosition: initialMousePosition,
    ),
  );

  UiInteractionCoordinator.instance.beginInteraction(
    interactionSource,
    deferVisualUpdates: true,
  );
  tickerMode.addListener(cancelWhenHidden);
  // This notifier belongs to the launching widget's disposal. Its overlay
  // cannot remain interactive after the host is gone.
  dismissOn?.addListener(removeImmediately);
  menuDismiss?.value?.call();
  menuDismiss?.value = cancelMenu;
  final stopTrackingHover = _enableMenuHoverOnMovement(() {
    hoverEnabled = true;
    entry.markNeedsBuild();
  });
  AppTransientOverlayState.openMenuCount.value++;
  overlayState.insert(entry);
  // A root overlay outlives its launching page. Remove its menu when that
  // route completes, including a pop before the menu's first layout.
  unawaited(hostRoute?.popped.then((_) => removeImmediately()));
  try {
    return await completer.future;
  } finally {
    stopTrackingHover();
    if (identical(menuDismiss?.value, cancelMenu)) menuDismiss?.value = null;
    AppTransientOverlayState.openMenuCount.value = math.max(
      0,
      AppTransientOverlayState.openMenuCount.value - 1,
    );
    tickerMode.removeListener(cancelWhenHidden);
    dismissOn?.removeListener(removeImmediately);
    entry.remove();
    entry.dispose();
    UiInteractionCoordinator.instance.cancelInteraction(interactionSource);
  }
}

class _MenuBackdropClipper extends CustomClipper<Path> {
  const _MenuBackdropClipper(
    this.highlightedBox,
    this.overlayBox,
    this.shape,
    this.textDirection,
  );

  final RenderBox highlightedBox;
  final RenderBox overlayBox;
  final ShapeBorder shape;
  final TextDirection textDirection;

  @override
  Path getClip(Size size) {
    final fullRect = Offset.zero & size;
    final backdrop = Path()..addRect(fullRect);
    if (!highlightedBox.attached ||
        !highlightedBox.hasSize ||
        !overlayBox.attached) {
      return backdrop;
    }
    var exclusion = shape
        .getOuterPath(
          Offset.zero & highlightedBox.size,
          textDirection: textDirection,
        )
        .transform(highlightedBox.getTransformTo(overlayBox).storage);

    // Intersect ancestor viewport clips as rects first, falling back to path
    // intersection only when the highlighted item is partially scrolled off.
    var visibleClip = fullRect;
    RenderObject child = highlightedBox;
    for (var parent = child.parent; parent != null; parent = parent.parent) {
      final clip = parent.describeApproximatePaintClip(child);
      if (clip != null && clip.isFinite) {
        final mapped = MatrixUtils.transformRect(
          parent.getTransformTo(overlayBox),
          clip,
        );
        visibleClip = visibleClip.intersect(mapped);
      }
      child = parent;
    }
    if (visibleClip.isEmpty) return backdrop;
    final exclusionBounds = exclusion.getBounds();
    if (!visibleClip.contains(exclusionBounds.topLeft) ||
        !visibleClip.contains(exclusionBounds.bottomRight)) {
      exclusion = Path.combine(
        PathOperation.intersect,
        exclusion,
        Path()..addRect(visibleClip),
      );
    }
    // Use even-odd fill instead of CPU PathOperation.difference polygon ops.
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(fullRect)
      ..addPath(exclusion, Offset.zero);
  }

  @override
  bool shouldReclip(_MenuBackdropClipper oldClipper) =>
      highlightedBox != oldClipper.highlightedBox ||
      overlayBox != oldClipper.overlayBox ||
      shape != oldClipper.shape ||
      textDirection != oldClipper.textDirection;
}

class _DockMenuOverlay<T> extends StatefulWidget {
  const _DockMenuOverlay({
    super.key,
    required this.position,
    required this.pointerAnchored,
    required this.contextMenu,
    required this.compact,
    required this.entries,
    required this.themes,
    required this.reducedMotion,
    required this.interactionSource,
    required this.hoverEnabled,
    required this.onResult,
    required this.externallyManagedDismiss,
    required this.menuInsets,
    this.backdropClipper,
    this.highlightedBox,
    this.highlightedItem,
    this.onHighlightDismissStart,
    this.initialMousePosition,
  });

  final RelativeRect position;
  final bool pointerAnchored;
  final bool contextMenu;
  final bool compact;
  final List<UnifiedMenuEntry<T>> entries;
  final CapturedThemes themes;
  final bool reducedMotion;
  final Object interactionSource;
  final bool hoverEnabled;
  final ValueChanged<T?> onResult;
  final bool externallyManagedDismiss;
  final CustomClipper<Path>? backdropClipper;
  final RenderBox? highlightedBox;
  final EdgeInsets menuInsets;
  final MenuHighlightedItem? highlightedItem;
  final double Function(bool)? onHighlightDismissStart;
  final Offset? initialMousePosition;

  @override
  State<_DockMenuOverlay<T>> createState() => _DockMenuOverlayState<T>();
}

class _DockMenuOverlayState<T> extends State<_DockMenuOverlay<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _dismissed = false;
  bool _started = false;
  bool _resultCompleted = false;
  T? _dismissValue;
  double _dismissStartValue = 0;
  double _dismissStartOpacity = 0;
  double _dismissEndOpacity = 0;
  Offset? _lastMousePosition;
  bool get _reducedMotion =>
      widget.reducedMotion || MediaQuery.disableAnimationsOf(context);
  Object get _interactionSource => widget.interactionSource;

  @override
  void initState() {
    super.initState();
    _lastMousePosition = widget.initialMousePosition;
    _controller = AnimationController(vsync: this)
      ..addStatusListener(_handleAnimationStatus);
    if (widget.highlightedItem != null) {
      _controller.addListener(_syncHighlight);
    }
  }

  double _openingOpacity(double progress) {
    final item = widget.highlightedItem!;
    final start = item.initialOpacity;
    // Right-click only releases existing hover, without adding a press tint.
    if (item.secondaryTap) {
      return start * (1 - _windowsMenuBackdropCurve.transform(progress));
    }
    const peak = 0.3;
    if (progress < peak) {
      return start + (1 - start) * Curves.easeOut.transform(progress / peak);
    }
    return 1 - Curves.easeInOut.transform((progress - peak) / (1 - peak));
  }

  void _syncHighlight() {
    if (_reducedMotion) return;
    final onFade = widget.highlightedItem!.onFade;
    if (!_dismissed) {
      onFade(_openingOpacity(_controller.value));
      return;
    }
    final remaining = _dismissStartValue == 0
        ? 0.0
        : (_controller.value / _dismissStartValue).clamp(0.0, 1.0);
    onFade(
      _dismissEndOpacity +
          (_dismissStartOpacity - _dismissEndOpacity) *
              _windowsMenuBackdropCurve.transform(remaining),
    );
  }

  bool _isMouseInsideHighlightedItem() {
    final position = _lastMousePosition;
    final box = widget.highlightedBox;
    if (position == null || box == null || !box.attached || !box.hasSize) {
      return false;
    }
    final local = box.globalToLocal(position);
    return (Offset.zero & box.size).contains(local);
  }

  void _handleAnimationStatus(AnimationStatus status) {
    final interaction = UiInteractionCoordinator.instance;
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.reverse) {
      interaction.beginInteraction(
        _interactionSource,
        deferVisualUpdates: true,
      );
    } else {
      interaction.endInteraction(_interactionSource);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final effects = AppInteractionEffects.of(context);
    _controller.duration = effects.menuEnterDuration;
    _controller.reverseDuration = effects.menuExitDuration;
    if (_reducedMotion) {
      _controller.value = _dismissed ? 0 : 1;
      final onFade = widget.highlightedItem?.onFade;
      if (onFade != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) onFade(0);
        });
      }
      UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
      if (_dismissed) _completeResult(_dismissValue);
    } else if (!_started) {
      _controller.forward(from: 0);
    }
    _started = true;
  }

  @override
  void dispose() {
    _controller.dispose();
    UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
    _completeResult(null);
    super.dispose();
  }

  Future<void> _dismiss(T? value) async {
    if (_dismissed) return;
    _dismissed = true;
    _dismissValue = value;
    if (widget.highlightedItem != null) {
      _dismissStartOpacity = _openingOpacity(_controller.value);
      _dismissEndOpacity =
          widget.onHighlightDismissStart?.call(
            _isMouseInsideHighlightedItem(),
          ) ??
          0;
    }
    try {
      if (!_reducedMotion) {
        _dismissStartValue = _controller.value;
        await _controller.reverse().orCancel;
      } else {
        widget.highlightedItem?.onFade(0);
      }
    } on TickerCanceled {
      return;
    }
    _completeResult(value);
  }

  void _completeResult(T? value) {
    if (_resultCompleted) return;
    _resultCompleted = true;
    widget.onResult(value);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: widget.externallyManagedDismiss,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !widget.externallyManagedDismiss) _dismiss(null);
      },
      child: MouseRegion(
        hitTestBehavior: HitTestBehavior.translucent,
        onExit: (_) => _lastMousePosition = null,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerHover: (event) {
            if (event.kind == PointerDeviceKind.mouse) {
              _lastMousePosition = event.position;
            }
          },
          onPointerMove: (event) {
            if (event.kind == PointerDeviceKind.mouse) {
              _lastMousePosition = event.position;
            }
          },
          onPointerDown: (event) {
            if (event.kind == PointerDeviceKind.mouse) {
              _lastMousePosition = event.position;
            } else {
              _lastMousePosition = null;
            }
          },
          child: widget.themes.wrap(
            LayoutBuilder(
              builder: (context, constraints) => _UnifiedPopupOverlay<T>(
                animation: _controller,
                anchorRect: widget.position.toRect(
                  Offset.zero &
                      widget.menuInsets.deflateSize(constraints.biggest),
                ),
                entries: widget.entries,
                isWindows: Theme.of(context).platform == TargetPlatform.windows,
                hoverEnabled: widget.hoverEnabled,
                pointerAnchored: widget.pointerAnchored,
                contextMenu: widget.contextMenu,
                compact: widget.compact,
                backdropClipper: widget.backdropClipper,
                menuInsets: widget.menuInsets,
                onDismiss: () => _dismiss(null),
                onSelected: _dismiss,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class UnifiedContextMenuRegion extends StatefulWidget {
  const UnifiedContextMenuRegion({
    super.key,
    required this.buildEntries,
    required this.shape,
    required this.child,
    this.enabled = true,
    this.skipTraversal = false,
    this.enableShortcuts = true,
    this.openOnAndroidLongPress = false,
    this.openOnWindowsLongPress = false,
    this.anchorToItemCorners = false,
    this.highlightPointer = false,
  });

  final FutureOr<List<UnifiedMenuEntry<VoidCallback>>> Function() buildEntries;
  final ShapeBorder shape;
  final Widget child;
  final bool enabled;
  final bool skipTraversal;
  final bool enableShortcuts;
  final bool openOnAndroidLongPress;
  final bool openOnWindowsLongPress;

  /// Places the menu outside the item's corners, choosing the least overlap
  /// when none of the available sides can fit it.
  final bool anchorToItemCorners;
  final bool highlightPointer;

  @override
  State<UnifiedContextMenuRegion> createState() =>
      _UnifiedContextMenuRegionState();
}

class _UnifiedContextMenuRegionState extends State<UnifiedContextMenuRegion> {
  final _hoveredChildren = <Object>{};
  final _menuOpacity = ValueNotifier<double>(0.0);
  bool _childHovered = false;
  bool _pressed = false;
  bool _hovered = false;
  bool _sawChildHover = false;
  bool _holdingHoverHandoff = false;
  int? _pointer;
  Offset? _touchOrigin;
  Timer? _minimumTouchFeedback;
  ValueNotifier<bool>? _menuDismissal;
  bool _loadingEntries = false;

  bool get _hasActiveHighlight =>
      _pressed || _hovered || _menuOpacity.value > 0;

  @override
  void didUpdateWidget(covariant UnifiedContextMenuRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || !widget.highlightPointer) {
      _clearPress(notify: false);
      _hovered = false;
    }
    if (widget.highlightPointer && !oldWidget.highlightPointer) {
      _hoveredChildren.clear();
      _childHovered = false;
    }
  }

  @override
  void dispose() {
    _minimumTouchFeedback?.cancel();
    _menuDismissal?.value = true;
    _menuOpacity.dispose();
    super.dispose();
  }

  void _setMenuOpacity(double value) {
    if (_menuOpacity.value == value) return;
    _menuOpacity.value = value;
  }

  void _handleChildHoverChanged(Object token, bool hovered) {
    final changed = hovered
        ? _hoveredChildren.add(token)
        : _hoveredChildren.remove(token);
    if (!changed) return;
    if (hovered) _sawChildHover = true;
    final nextHovered = _hoveredChildren.isNotEmpty;
    if (!nextHovered && !_childHovered) return;

    void sync() {
      if (!mounted) return;
      final hadActiveHighlight = _hasActiveHighlight;
      final releasingHandoff = nextHovered && _holdingHoverHandoff;
      if (releasingHandoff) {
        _holdingHoverHandoff = false;
        _menuOpacity.value = 0;
      }
      _childHovered = nextHovered;
      if (hadActiveHighlight || releasingHandoff) {
        setState(() {});
      }
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_hasActiveHighlight || _holdingHoverHandoff) {
        WidgetsBinding.instance.addPostFrameCallback((_) => sync());
      } else {
        _childHovered = nextHovered;
      }
    } else {
      sync();
    }
  }

  void _clearPress({bool notify = true}) {
    _pointer = null;
    _touchOrigin = null;
    _minimumTouchFeedback?.cancel();
    _minimumTouchFeedback = null;
    if (!_pressed) return;
    if (notify && mounted) {
      setState(() => _pressed = false);
    } else {
      _pressed = false;
    }
  }

  void _handlePointerDown(PointerDownEvent event, {required bool android}) {
    final touchOnly = android;
    if (!widget.enabled ||
        _pointer != null ||
        event.buttons != kPrimaryButton ||
        (touchOnly && event.kind != PointerDeviceKind.touch)) {
      return;
    }
    _minimumTouchFeedback?.cancel();
    _minimumTouchFeedback = null;
    _pointer = event.pointer;
    if (android && event.kind == PointerDeviceKind.touch) {
      _touchOrigin = event.position;
      _minimumTouchFeedback = Timer(kAppQuickTapFeedback, () {
        _minimumTouchFeedback = null;
        if (_pointer == null) _clearPress();
      });
    }
    if (!_pressed) setState(() => _pressed = true);
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_pointer != event.pointer) return;
    final size = context.size;
    final origin = _touchOrigin;
    if (size == null ||
        !(Offset.zero & size).contains(event.localPosition) ||
        (origin != null &&
            (event.position - origin).distance >
                computeHitSlop(
                  event.kind,
                  MediaQuery.gestureSettingsOf(context),
                ))) {
      _clearPress();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (_pointer != event.pointer) return;
    _pointer = null;
    _touchOrigin = null;
    if (_minimumTouchFeedback == null) _clearPress();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (_pointer == event.pointer) _clearPress();
  }

  Future<void> _openMenu([
    Offset? globalPosition,
    bool fromLongPress = false,
    Offset? initialMousePosition,
  ]) async {
    if (!widget.enabled || _menuDismissal != null || _loadingEntries) return;
    final result = widget.buildEntries();
    final List<UnifiedMenuEntry<VoidCallback>> items;
    if (result is Future<List<UnifiedMenuEntry<VoidCallback>>>) {
      _loadingEntries = true;
      try {
        items = await result;
      } finally {
        _loadingEntries = false;
      }
    } else {
      items = result;
    }
    if (!mounted || !widget.enabled || items.isEmpty) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final entries = availableMenuEntries(items);
    if (entries.isEmpty) return;
    final scheme = Theme.of(context).colorScheme;
    final pressedAlpha = appPressedTint(scheme).a;
    final hoverAlpha = appHoverTint(scheme).a;
    final hoverRatio = pressedAlpha > 0 ? hoverAlpha / pressedAlpha : 0.0;
    final secondaryTap = globalPosition != null && !fromLongPress;
    final openedFromHover = !fromLongPress && (_childHovered || _hovered);
    final openStartOpacity = fromLongPress
        ? 1.0
        : openedFromHover
        ? hoverRatio
        : 0.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    _clearPress();
    var closeEndOpacity = 0.0;

    final dismissal = ValueNotifier(false);
    _menuDismissal = dismissal;
    final releaseHoverLock = MarqueePauseScope.holdForContextMenu(context);
    _holdingHoverHandoff = false;
    _setMenuOpacity(reduceMotion ? 0.0 : openStartOpacity);
    final VoidCallback? action;
    try {
      action = await _showUnifiedContextMenu<VoidCallback>(
        context: context,
        globalPosition:
            globalPosition ?? box.localToGlobal(box.size.center(Offset.zero)),
        globalAnchorRect: widget.anchorToItemCorners
            ? MatrixUtils.transformRect(
                box.getTransformTo(null),
                Offset.zero & box.size,
              )
            : null,
        entries: entries,
        dismissOn: dismissal,
        initialMousePosition: initialMousePosition,
        onHighlightDismissStart: (pointerInsideItem) {
          closeEndOpacity =
              pointerInsideItem &&
                  (openedFromHover || _sawChildHover || widget.highlightPointer)
              ? hoverRatio
              : 0.0;
          return closeEndOpacity;
        },
        highlightedItem: (
          initialOpacity: openStartOpacity,
          secondaryTap: secondaryTap,
          context: context,
          shape: widget.shape,
          onFade: _setMenuOpacity,
        ),
      );
    } finally {
      releaseHoverLock();
      dismissal.dispose();
      _menuDismissal = null;
      if (mounted) {
        final currentlyHovered = _childHovered || _hovered;
        if (closeEndOpacity > 0 && !currentlyHovered) {
          _holdingHoverHandoff = true;
          _setMenuOpacity(closeEndOpacity);
          // Hold resting hover tint across the single frame before MouseTracker
          // re-enters the underlying item after the overlay barrier is removed.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_holdingHoverHandoff) return;
            SchedulerBinding.instance.scheduleFrame();
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _holdingHoverHandoff) {
                _holdingHoverHandoff = false;
                _setMenuOpacity(0);
              }
            });
          });
        } else {
          _holdingHoverHandoff = false;
          _setMenuOpacity(0);
        }
      }
    }
    if (mounted && widget.enabled) action?.call();
  }

  void _handlePointerHover(bool hovered) {
    if (!hovered) {
      if (_hovered) setState(() => _hovered = false);
      return;
    }
    if (!widget.enabled) {
      return;
    }
    if (_holdingHoverHandoff) {
      _holdingHoverHandoff = false;
      _menuOpacity.value = 0;
    }
    if (!_hovered) {
      setState(() => _hovered = true);
    } else if (_menuOpacity.value == 0) {
      setState(() {});
    }
  }

  KeyEventResult _handleShortcutKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || !widget.enabled) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.contextMenu &&
        !keyboard.isShiftPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed) {
      unawaited(_openMenu());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f10 &&
        keyboard.isShiftPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed) {
      unawaited(_openMenu());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Decoration _buildForegroundDecoration(
    ColorScheme scheme,
    double menuOpacity,
  ) {
    if (!_pressed && !_hovered && menuOpacity <= 0) {
      return const BoxDecoration();
    }
    final pressedTint = appPressedTint(scheme);
    final hoverTint = appHoverTint(scheme);
    final childHovered = !widget.highlightPointer && _childHovered;
    final targetAlpha = _pressed
        ? pressedTint.a
        : math.max(pressedTint.a * menuOpacity, _hovered ? hoverTint.a : 0.0);
    final double foregroundAlpha;
    if (targetAlpha <= 0) {
      foregroundAlpha = 0.0;
    } else if (childHovered) {
      // A descendant AppEntryInkWell already paints hoverTint underneath;
      // paint only the residual alpha needed for srcOver to equal targetAlpha.
      final residual = (targetAlpha - hoverTint.a) / (1.0 - hoverTint.a);
      foregroundAlpha = residual > 0.0001 ? residual : 0.0;
    } else {
      foregroundAlpha = targetAlpha;
    }
    if (foregroundAlpha <= 0) return const BoxDecoration();
    final shape = widget.shape;
    return ShapeDecoration(
      color: pressedTint.withValues(alpha: foregroundAlpha),
      shape: shape is OutlinedBorder
          ? shape.copyWith(side: BorderSide.none)
          : shape,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final platform = theme.platform;
    final isWindows = platform == TargetPlatform.windows;
    final opensOnLongPress =
        widget.enabled &&
        (switch (platform) {
          TargetPlatform.android => widget.openOnAndroidLongPress,
          TargetPlatform.windows => widget.openOnWindowsLongPress,
          _ => false,
        });
    final opensOnSecondaryTap =
        widget.enabled &&
        (platform != TargetPlatform.android || !widget.openOnAndroidLongPress);

    final trackedChild = widget.highlightPointer
        ? widget.child
        : AppEntryHoverScope(
            onHoverChanged: _handleChildHoverChanged,
            child: widget.child,
          );

    // Keep the foreground DecoratedBox stably mounted around child so toggling
    // menu or pointer highlight never unmounts and remounts the item subtree,
    // while handling pointer/context-menu gestures lazily in the same box.
    // Scope menu-opacity fade frames to ValueListenableBuilder so opening and
    // closing a context menu never invokes setState on the card region.
    final Widget surface = ValueListenableBuilder<double>(
      valueListenable: _menuOpacity,
      child: trackedChild,
      builder: (context, menuOpacity, child) => _ContextMenuSurface(
        decoration: _buildForegroundDecoration(theme.colorScheme, menuOpacity),
        enabled: widget.enabled,
        highlightPointer: widget.highlightPointer,
        trackHover: widget.highlightPointer && isWindows,
        opensOnSecondaryTap: opensOnSecondaryTap,
        opensOnLongPress: opensOnLongPress,
        onPointerDown: widget.highlightPointer
            ? (event) => _handlePointerDown(event, android: !isWindows)
            : null,
        onPointerMove: widget.highlightPointer ? _handlePointerMove : null,
        onPointerUp: widget.highlightPointer ? _handlePointerUp : null,
        onPointerCancel: widget.highlightPointer ? _handlePointerCancel : null,
        onHoverChanged: widget.highlightPointer && isWindows
            ? _handlePointerHover
            : null,
        onSecondaryTapUp: opensOnSecondaryTap
            ? (details) => unawaited(
                _openMenu(
                  details.globalPosition,
                  false,
                  details.kind == PointerDeviceKind.mouse
                      ? details.globalPosition
                      : null,
                ),
              )
            : null,
        onLongPressStart: opensOnLongPress
            ? (details) {
                unawaited(
                  AppInteractionFeedback.trigger(
                    AppInteractionFeedbackType.selection,
                  ),
                );
                unawaited(_openMenu(details.globalPosition, true));
              }
            : null,
        child: child!,
      ),
    );

    if (!widget.enableShortcuts) {
      return surface;
    }

    return Focus(
      canRequestFocus: widget.enabled,
      skipTraversal: widget.skipTraversal,
      onKeyEvent: _handleShortcutKey,
      child: surface,
    );
  }
}

class _ContextMenuSurface extends DecoratedBox {
  const _ContextMenuSurface({
    required super.decoration,
    required this.enabled,
    required this.highlightPointer,
    required this.trackHover,
    required this.opensOnSecondaryTap,
    required this.opensOnLongPress,
    required this.onPointerDown,
    required this.onPointerMove,
    required this.onPointerUp,
    required this.onPointerCancel,
    required this.onHoverChanged,
    required this.onSecondaryTapUp,
    required this.onLongPressStart,
    required super.child,
  }) : super(position: DecorationPosition.foreground);

  final bool enabled;
  final bool highlightPointer;
  final bool trackHover;
  final bool opensOnSecondaryTap;
  final bool opensOnLongPress;
  final PointerDownEventListener? onPointerDown;
  final PointerMoveEventListener? onPointerMove;
  final PointerUpEventListener? onPointerUp;
  final PointerCancelEventListener? onPointerCancel;
  final ValueChanged<bool>? onHoverChanged;
  final GestureTapUpCallback? onSecondaryTapUp;
  final GestureLongPressStartCallback? onLongPressStart;

  @override
  _RenderContextMenuSurface createRenderObject(BuildContext context) =>
      _RenderContextMenuSurface(
        decoration: decoration,
        position: position,
        configuration: createLocalImageConfiguration(context),
        enabled: enabled,
        highlightPointer: highlightPointer,
        trackHover: trackHover,
        opensOnSecondaryTap: opensOnSecondaryTap,
        opensOnLongPress: opensOnLongPress,
        onPointerDown: onPointerDown,
        onPointerMove: onPointerMove,
        onPointerUp: onPointerUp,
        onPointerCancel: onPointerCancel,
        onHoverChanged: onHoverChanged,
        onSecondaryTapUp: onSecondaryTapUp,
        onLongPressStart: onLongPressStart,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderContextMenuSurface renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.updateInteraction(
      enabled: enabled,
      highlightPointer: highlightPointer,
      trackHover: trackHover,
      opensOnSecondaryTap: opensOnSecondaryTap,
      opensOnLongPress: opensOnLongPress,
      onPointerDown: onPointerDown,
      onPointerMove: onPointerMove,
      onPointerUp: onPointerUp,
      onPointerCancel: onPointerCancel,
      onHoverChanged: onHoverChanged,
      onSecondaryTapUp: onSecondaryTapUp,
      onLongPressStart: onLongPressStart,
    );
  }
}

class _RenderContextMenuSurface extends RenderDecoratedBox
    implements MouseTrackerAnnotation {
  _RenderContextMenuSurface({
    required super.decoration,
    required super.position,
    required super.configuration,
    required bool enabled,
    required bool highlightPointer,
    required bool trackHover,
    required bool opensOnSecondaryTap,
    required bool opensOnLongPress,
    required PointerDownEventListener? onPointerDown,
    required PointerMoveEventListener? onPointerMove,
    required PointerUpEventListener? onPointerUp,
    required PointerCancelEventListener? onPointerCancel,
    required ValueChanged<bool>? onHoverChanged,
    required GestureTapUpCallback? onSecondaryTapUp,
    required GestureLongPressStartCallback? onLongPressStart,
  }) : _enabled = enabled,
       _highlightPointer = highlightPointer,
       _trackHover = trackHover,
       _opensOnSecondaryTap = opensOnSecondaryTap,
       _opensOnLongPress = opensOnLongPress,
       _onPointerDown = onPointerDown,
       _onPointerMove = onPointerMove,
       _onPointerUp = onPointerUp,
       _onPointerCancel = onPointerCancel,
       _onHoverChanged = onHoverChanged,
       _onSecondaryTapUp = onSecondaryTapUp,
       _onLongPressStart = onLongPressStart;

  bool _enabled;
  bool _highlightPointer;
  bool _trackHover;
  bool _opensOnSecondaryTap;
  bool _opensOnLongPress;
  PointerDownEventListener? _onPointerDown;
  PointerMoveEventListener? _onPointerMove;
  PointerUpEventListener? _onPointerUp;
  PointerCancelEventListener? _onPointerCancel;
  ValueChanged<bool>? _onHoverChanged;
  GestureTapUpCallback? _onSecondaryTapUp;
  GestureLongPressStartCallback? _onLongPressStart;
  TapGestureRecognizer? _secondaryTapRecognizer;
  LongPressGestureRecognizer? _longPressRecognizer;

  void updateInteraction({
    required bool enabled,
    required bool highlightPointer,
    required bool trackHover,
    required bool opensOnSecondaryTap,
    required bool opensOnLongPress,
    required PointerDownEventListener? onPointerDown,
    required PointerMoveEventListener? onPointerMove,
    required PointerUpEventListener? onPointerUp,
    required PointerCancelEventListener? onPointerCancel,
    required ValueChanged<bool>? onHoverChanged,
    required GestureTapUpCallback? onSecondaryTapUp,
    required GestureLongPressStartCallback? onLongPressStart,
  }) {
    _enabled = enabled;
    _highlightPointer = highlightPointer;
    _trackHover = trackHover;
    _opensOnSecondaryTap = opensOnSecondaryTap;
    _opensOnLongPress = opensOnLongPress;
    _onPointerDown = onPointerDown;
    _onPointerMove = onPointerMove;
    _onPointerUp = onPointerUp;
    _onPointerCancel = onPointerCancel;
    _onHoverChanged = onHoverChanged;
    _onSecondaryTapUp = onSecondaryTapUp;
    _onLongPressStart = onLongPressStart;
    if (!opensOnSecondaryTap) {
      _secondaryTapRecognizer?.dispose();
      _secondaryTapRecognizer = null;
    }
    if (!opensOnLongPress) {
      _longPressRecognizer?.dispose();
      _longPressRecognizer = null;
    }
  }

  void _disposeRecognizers() {
    _secondaryTapRecognizer?.dispose();
    _secondaryTapRecognizer = null;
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
  bool hitTestSelf(Offset position) => true;

  @override
  bool get validForMouseTracker => attached && _trackHover;

  @override
  MouseCursor get cursor => _trackHover && _enabled
      ? SystemMouseCursors.contextMenu
      : MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter =>
      _trackHover && _enabled ? _handleEnter : null;

  @override
  PointerExitEventListener? get onExit => _trackHover ? _handleExit : null;

  void _handleEnter(PointerEnterEvent _) => _onHoverChanged?.call(true);

  void _handleExit(PointerExitEvent _) => _onHoverChanged?.call(false);

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (_highlightPointer) {
      if (event is PointerDownEvent) {
        _onPointerDown?.call(event);
      } else if (event is PointerMoveEvent) {
        _onPointerMove?.call(event);
      } else if (event is PointerUpEvent) {
        _onPointerUp?.call(event);
      } else if (event is PointerCancelEvent) {
        _onPointerCancel?.call(event);
      }
    }
    if (event is PointerDownEvent) {
      if (_opensOnSecondaryTap &&
          (event.buttons == kSecondaryMouseButton ||
              event.buttons == kSecondaryStylusButton)) {
        final recognizer = _secondaryTapRecognizer ??= TapGestureRecognizer()
          ..onSecondaryTapUp = (details) {
            _onSecondaryTapUp?.call(details);
          };
        recognizer.addPointer(event);
      }
      if (_opensOnLongPress &&
          (event.kind != PointerDeviceKind.mouse ||
              event.buttons == kPrimaryMouseButton)) {
        final recognizer = _longPressRecognizer ??= LongPressGestureRecognizer()
          ..onLongPressStart = (details) {
            _onLongPressStart?.call(details);
          };
        recognizer.addPointer(event);
      }
    }
  }
}

Future<T?> showUnifiedContextMenu<T>({
  required BuildContext context,
  required Offset globalPosition,
  required List<UnifiedMenuEntry<T>> entries,
  Rect? globalAnchorRect,
  bool compact = false,
  Listenable? dismissOn,
  MenuHighlightedItem? highlightedItem,
  double Function(bool)? onHighlightDismissStart,
  Offset? initialMousePosition,
}) => _showUnifiedContextMenu<T>(
  context: context,
  globalPosition: globalPosition,
  globalAnchorRect: globalAnchorRect,
  compact: compact,
  entries: availableMenuEntries(entries),
  dismissOn: dismissOn,
  highlightedItem: highlightedItem,
  onHighlightDismissStart: onHighlightDismissStart,
  initialMousePosition: initialMousePosition,
);

Future<T?> _showUnifiedContextMenu<T>({
  required BuildContext context,
  required Offset globalPosition,
  required List<UnifiedMenuEntry<T>> entries,
  Rect? globalAnchorRect,
  bool compact = false,
  Listenable? dismissOn,
  MenuHighlightedItem? highlightedItem,
  double Function(bool)? onHighlightDismissStart,
  Offset? initialMousePosition,
}) {
  if (entries.isEmpty) return Future<T?>.value();
  final localOverlay = MobileOverlayInset.menuOverlayOf(context);
  final overlay = localOverlay ?? Overlay.of(context);
  final box = overlay.context.findRenderObject()! as RenderBox;
  final point = box.globalToLocal(globalPosition);
  // A point keeps pointer placement; item bounds opt into corner placement.
  final position = RelativeRect.fromRect(
    globalAnchorRect == null
        ? point & Size.zero
        : Rect.fromPoints(
            box.globalToLocal(globalAnchorRect.topLeft),
            box.globalToLocal(globalAnchorRect.bottomRight),
          ),
    Offset.zero & box.size,
  );
  return _showDockAwareMenu<T>(
    context: context,
    position: position,
    entries: entries,
    pointerAnchored: true,
    compact: compact,
    dismissOn: dismissOn,
    highlightedItem: highlightedItem,
    onHighlightDismissStart: onHighlightDismissStart,
    initialMousePosition: initialMousePosition,
  );
}

Widget buildAppEditableTextMenu(
  BuildContext context,
  EditableTextState state,
) => _buildTextSelectionMenu(
  context,
  state.contextMenuAnchors,
  state.contextMenuButtonItems,
);

Widget buildAppSelectableTextMenu(
  BuildContext context,
  SelectableRegionState state,
) => _buildTextSelectionMenu(
  context,
  state.contextMenuAnchors,
  state.contextMenuButtonItems,
);

Widget _buildTextSelectionMenu(
  BuildContext context,
  TextSelectionToolbarAnchors anchors,
  List<ContextMenuButtonItem> items,
) {
  if (Theme.of(context).platform == TargetPlatform.android) {
    if (items.isEmpty) return const SizedBox.shrink();
    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      toolbarBuilder: (context, child) => _ContextMenuSize(
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          elevation: 2,
          child: child,
        ),
      ),
      children: AdaptiveTextSelectionToolbar.getAdaptiveButtons(
        context,
        items,
      ).toList(),
    );
  }
  if (Theme.of(context).platform != TargetPlatform.windows) {
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: anchors,
      buttonItems: items,
    );
  }

  final entries = [
    for (final item in items)
      if (item.onPressed case final onPressed?)
        UnifiedMenuEntry.action(
          value: onPressed,
          label: AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
          icon: switch (item.type) {
            ContextMenuButtonType.cut => Icons.content_cut_rounded,
            ContextMenuButtonType.copy => Icons.content_copy_rounded,
            ContextMenuButtonType.paste => Icons.content_paste_rounded,
            ContextMenuButtonType.selectAll => Icons.select_all_rounded,
            ContextMenuButtonType.delete => Icons.delete_outline_rounded,
            ContextMenuButtonType.share => Icons.share_rounded,
            ContextMenuButtonType.lookUp ||
            ContextMenuButtonType.searchWeb => Icons.search_rounded,
            _ => null,
          },
        ),
  ];
  if (entries.isEmpty) return const SizedBox.shrink();

  final anchor = anchors.primaryAnchor;
  final disableAnimations =
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  return _TextSelectionMenuEntrance(
    anchor: anchor,
    entries: entries,
    disableAnimations: disableAnimations,
    onSelected: (action) => action(),
  );
}

class _TextSelectionMenuEntrance extends StatefulWidget {
  const _TextSelectionMenuEntrance({
    required this.anchor,
    required this.entries,
    required this.disableAnimations,
    required this.onSelected,
  });

  final Offset anchor;
  final List<UnifiedMenuEntry<VoidCallback>> entries;
  final bool disableAnimations;
  final ValueChanged<VoidCallback> onSelected;

  @override
  State<_TextSelectionMenuEntrance> createState() =>
      _TextSelectionMenuEntranceState();
}

class _TextSelectionMenuEntranceState extends State<_TextSelectionMenuEntrance>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  late final AnimationController _controller;
  late final CurvedAnimation _curved;
  late Animation<double> _scale;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
    );
    _curved = CurvedAnimation(parent: _controller, curve: kAppSpringCurve);
    _portal.show();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final effects = AppInteractionEffects.of(context);
    _curved.curve = effects.overlayCurve;
    _scale = _curved.drive(
      Tween<double>(begin: effects.selectionMenuBeginScale, end: 1),
    );
    if (widget.disableAnimations ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      _controller.value = 1;
    } else if (!_started) {
      _controller.forward(from: 0);
    }
    _started = true;
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Render into the Overlay directly so Flutter's internal selection toolbar
    // FadeTransition does not wrap the glass BackdropFilter in an OpacityLayer.
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) {
        final disableAnimations =
            widget.disableAnimations ||
            (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
        final card = _UnifiedPopupMenuCard<VoidCallback>(
          entries: widget.entries,
          fitContent: false,
          contextMenu: true,
          appearance: disableAnimations ? null : _curved,
          onSelected: widget.onSelected,
        );
        return TapRegion(
          groupId: SelectableRegion,
          child: TextFieldTapRegion(
            child: CustomSingleChildLayout(
              delegate: _PopupMenuPositionDelegate(
                preferredLeft: widget.anchor.dx,
                preferredRight: widget.anchor.dx,
                preferredTop: widget.anchor.dy,
                menuWidth: _textSelectionMenuWidth,
              ),
              child:
                  disableAnimations ||
                      !AppInteractionEffects.of(context).animateDecorativeScale
                  ? card
                  : ScaleTransition(
                      scale: _scale,
                      alignment: Alignment.topLeft,
                      child: card,
                    ),
            ),
          ),
        );
      },
      child: const SizedBox.shrink(),
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../core/widgets/app_buttons.dart' show appHoverTint, appPressedTint;
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/app_search_page.dart';
import '../../core/widgets/app_tap_highlight.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/library_like_cards.dart' show WorkCardThemeScope;
import '../../core/widgets/marquee_text.dart' show MarqueePauseScope;
import '../../core/widgets/scroll_activity_gate.dart';
import '../../core/widgets/unified_popup_menu.dart';
import '../../features/asmr/presentation/asmr_tab.dart';
import '../../features/library/presentation/library_search_page.dart';
import '../../features/player/presentation/playlist/session_detail_route.dart';
import '../localization/app_language_en.dart';
import '../localization/app_language_ja.dart';
import '../localization/app_language_zh.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';
import 'work_detail_navigation.dart';

enum _ElementAction {
  onlineSearch('element_online_search', Icons.travel_explore_rounded),
  localSearch('element_local_search', Icons.search_rounded),
  copy('element_copy', Icons.content_copy_rounded);

  const _ElementAction(this.labelKey, this.icon);
  final String labelKey;
  final IconData icon;
}

class ElementActionMenu extends StatelessWidget {
  const ElementActionMenu({
    super.key,
    required this.value,
    required this.onCopy,
    required this.child,
    this.shape,
  }) : _isWorkCard = false;

  const ElementActionMenu.workCard(this.value, this.child, {super.key})
    : onCopy = null,
      shape = null,
      _isWorkCard = true;

  final String value;
  final VoidCallback? onCopy;
  final Widget child;
  final ShapeBorder? shape;
  final bool _isWorkCard;

  Future<void> _runAction(
    BuildContext context,
    _ElementAction action,
    String copiedLabel,
  ) async {
    final searchPage = switch (action) {
      _ElementAction.onlineSearch => AsmrSearchPage(initialQuery: value),
      _ElementAction.localSearch => LibrarySearchPage(initialQuery: value),
      _ElementAction.copy => null,
    };
    if (searchPage == null) {
      if (onCopy case final copy?) {
        copy();
      } else {
        unawaited(Clipboard.setData(ClipboardData(text: value)));
        showAppSnackBar(
          context,
          copiedLabel.replaceAll('{value}', value),
          icon: Icons.content_copy_rounded,
        );
      }
      return;
    }
    final origin = readAppRoute(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final navigation = WorkDetailNavigationScope.maybeOf(context);
    final keepDetailPane =
        !(origin is SessionDetailRoute && origin.requiresPortraitRestore) &&
        WorkDetailNavigationScope.isLandscapeOf(context);
    // Rotating back can dispose this inline element while its route stays alive.
    if (origin is SessionDetailRoute) await origin.prepareForExit();
    if (!navigator.mounted ||
        (origin is SessionDetailRoute && !origin.isCurrent)) {
      return;
    }
    PageRoute<void> buildSearchRoute(BuildContext routeContext) =>
        buildAppSearchPageRoute(context: routeContext, child: searchPage);

    if (navigation != null) {
      await navigation.openFromMain(
        buildSearchRoute,
        keepDetailPane: keepDetailPane,
        origin: origin,
      );
      return;
    }
    await navigator.pushAndRemoveUntil<void>(
      buildSearchRoute(navigator.context),
      (route) => route.isFirst,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (value.isEmpty || value.trim().isEmpty) return child;
    if (_isWorkCard) {
      final scope = WorkCardThemeScope.readOf(context);
      final TargetPlatform platform;
      final ColorScheme colorScheme;
      final double radius;
      if (scope != null) {
        platform = scope.platform;
        colorScheme = scope.colorScheme;
        radius = scope.borderRadius;
      } else {
        final theme = Theme.of(context);
        platform = theme.platform;
        colorScheme = theme.colorScheme;
        radius =
            theme.extension<AppDesignTokens>()?.radiusSmall ?? AppRadius.small;
      }
      return _WorkCardElementActionRegion(
        value: value,
        platform: platform,
        colorScheme: colorScheme,
        borderRadius: radius,
        onAction: _runAction,
        child: child,
      );
    }
    final theme = Theme.of(context);
    final radius =
        theme.extension<AppDesignTokens>()?.radiusSmall ?? AppRadius.small;
    final labels = _elementActionLabelsFor(context);
    final resolvedShape =
        shape ?? RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
    final content = theme.platform == TargetPlatform.windows
        ? MouseRegion(cursor: SystemMouseCursors.contextMenu, child: child)
        : child;
    return UnifiedContextMenuRegion(
      key: ValueKey(value),
      shape: resolvedShape,
      skipTraversal: true,
      openOnAndroidLongPress: true,
      anchorToItemCorners: true,
      buildEntries: () => [
        for (final action in _ElementAction.values)
          UnifiedMenuEntry.action(
            value: () => unawaited(
              _runAction(context, action, labels['copied_to_clipboard']!),
            ),
            label: labels[action.labelKey]!,
            icon: action.icon,
          ),
      ],
      child: content,
    );
  }
}

Map<String, String> _elementActionLabelsFor(BuildContext context) =>
    switch (Localizations.localeOf(context).languageCode) {
      'zh' => appLanguageZh,
      'ja' => appLanguageJa,
      _ => appLanguageEn,
    };

typedef _RunElementAction =
    Future<void> Function(
      BuildContext context,
      _ElementAction action,
      String copiedLabel,
    );

/// Single-RenderObject context-menu trigger for work-card metadata elements.
/// Keeps hover, press feedback, parent-splash exclusion, and lazy gesture
/// recognizers without mounting a 15-element [UnifiedContextMenuRegion] tree
/// for every tag, voice actor, and badge in a scrolling list.
class _WorkCardElementActionRegion extends SingleChildRenderObjectWidget {
  const _WorkCardElementActionRegion({
    required this.value,
    required this.platform,
    required this.colorScheme,
    required this.borderRadius,
    required this.onAction,
    required super.child,
  });

  final String value;
  final TargetPlatform platform;
  final ColorScheme colorScheme;
  final double borderRadius;
  final _RunElementAction onAction;

  @override
  _RenderWorkCardElementAction createRenderObject(BuildContext context) =>
      _RenderWorkCardElementAction(
        context: context,
        value: value,
        platform: platform,
        colorScheme: colorScheme,
        borderRadius: borderRadius,
        onAction: onAction,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderWorkCardElementAction renderObject,
  ) {
    renderObject.update(
      context: context,
      value: value,
      platform: platform,
      colorScheme: colorScheme,
      borderRadius: borderRadius,
      onAction: onAction,
    );
  }
}

class _RenderWorkCardElementAction extends RenderProxyBox
    implements MouseTrackerAnnotation, EntrySplashExclusionTarget {
  _RenderWorkCardElementAction({
    required BuildContext context,
    required String value,
    required TargetPlatform platform,
    required ColorScheme colorScheme,
    required double borderRadius,
    required _RunElementAction onAction,
  }) : _context = context,
       _value = value,
       _platform = platform,
       _colorScheme = colorScheme,
       _borderRadius = borderRadius,
       _onAction = onAction;

  BuildContext _context;
  String _value;
  TargetPlatform _platform;
  ColorScheme _colorScheme;
  double _borderRadius;
  _RunElementAction _onAction;

  bool _pressed = false;
  bool _hovered = false;
  bool _holdingHoverHandoff = false;
  double _menuOpacity = 0.0;
  int? _pointer;
  Offset? _touchOrigin;
  Timer? _minimumTouchFeedback;
  ValueNotifier<bool>? _menuDismissal;
  TapGestureRecognizer? _tapRecognizer;
  LongPressGestureRecognizer? _longPressRecognizer;

  bool get _isWindows => _platform == TargetPlatform.windows;

  void update({
    required BuildContext context,
    required String value,
    required TargetPlatform platform,
    required ColorScheme colorScheme,
    required double borderRadius,
    required _RunElementAction onAction,
  }) {
    final needsPaint =
        (_pressed || _hovered || _menuOpacity > 0) &&
        (_colorScheme != colorScheme || _borderRadius != borderRadius);
    _context = context;
    _value = value;
    if (_platform != platform) {
      _platform = platform;
      _hovered = false;
      _disposeRecognizers();
      markNeedsPaint();
    } else if (needsPaint) {
      markNeedsPaint();
    }
    _colorScheme = colorScheme;
    _borderRadius = borderRadius;
    _onAction = onAction;
  }

  void _disposeRecognizers() {
    _tapRecognizer?.dispose();
    _tapRecognizer = null;
    _longPressRecognizer?.dispose();
    _longPressRecognizer = null;
  }

  void _clearPress({bool notify = true}) {
    _pointer = null;
    _touchOrigin = null;
    _minimumTouchFeedback?.cancel();
    _minimumTouchFeedback = null;
    if (!_pressed) return;
    _pressed = false;
    if (notify && attached) markNeedsPaint();
  }

  @override
  void detach() {
    _clearPress(notify: false);
    _hovered = false;
    _holdingHoverHandoff = false;
    _menuOpacity = 0.0;
    _menuDismissal?.value = true;
    _disposeRecognizers();
    super.detach();
  }

  @override
  void dispose() {
    _minimumTouchFeedback?.cancel();
    _minimumTouchFeedback = null;
    _menuDismissal?.value = true;
    _disposeRecognizers();
    super.dispose();
  }

  @override
  bool get validForMouseTracker => attached && _isWindows;

  @override
  MouseCursor get cursor =>
      _isWindows ? SystemMouseCursors.contextMenu : MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter =>
      _isWindows ? _handleMouseEnter : null;

  @override
  PointerExitEventListener? get onExit => _isWindows ? _handleMouseExit : null;

  void _handleMouseEnter(PointerEnterEvent _) {
    if (!attached || !_context.mounted) return;
    if (ScrollActivityGate.isScrollingWithoutDependencyOf(_context)) return;
    var needsPaint = false;
    if (_holdingHoverHandoff) {
      _holdingHoverHandoff = false;
      if (_menuOpacity != 0.0) {
        _menuOpacity = 0.0;
        needsPaint = true;
      }
    }
    if (!_hovered) {
      _hovered = true;
      needsPaint = true;
    }
    if (needsPaint) markNeedsPaint();
  }

  void _handleMouseExit(PointerExitEvent _) {
    if (_hovered) {
      _hovered = false;
      if (attached) markNeedsPaint();
    }
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (!attached || !_context.mounted) return;
    if (event is PointerDownEvent) {
      if (_isWindows && event.buttons == kSecondaryMouseButton) {
        final tap = _tapRecognizer ??= TapGestureRecognizer()
          ..onSecondaryTapUp = _handleSecondaryTapUp;
        tap.addPointer(event);
        return;
      }
      if (event.buttons != kPrimaryButton) return;
      final isAndroid = !_isWindows;
      if (isAndroid && event.kind != PointerDeviceKind.touch) return;
      if (isAndroid) {
        final longPress = _longPressRecognizer ??= LongPressGestureRecognizer()
          ..onLongPressStart = _handleLongPressStart;
        longPress.addPointer(event);
      }
      if (_pointer != null) return;
      _minimumTouchFeedback?.cancel();
      _minimumTouchFeedback = null;
      _pointer = event.pointer;
      if (isAndroid) {
        _touchOrigin = event.position;
        _minimumTouchFeedback = Timer(kAppQuickTapFeedback, () {
          _minimumTouchFeedback = null;
          if (_pointer == null) _clearPress();
        });
      }
      if (!_pressed) {
        _pressed = true;
        markNeedsPaint();
      }
    } else if (event is PointerMoveEvent) {
      if (_pointer != event.pointer) return;
      final origin = _touchOrigin;
      if (!hasSize ||
          !(Offset.zero & size).contains(event.localPosition) ||
          (origin != null &&
              (event.position - origin).distance >
                  computeHitSlop(
                    event.kind,
                    MediaQuery.gestureSettingsOf(_context),
                  ))) {
        _clearPress();
      }
    } else if (event is PointerUpEvent) {
      if (_pointer != event.pointer) return;
      _pointer = null;
      _touchOrigin = null;
      if (_minimumTouchFeedback == null) _clearPress();
    } else if (event is PointerCancelEvent) {
      if (_pointer == event.pointer) _clearPress();
    }
  }

  void _handleSecondaryTapUp(TapUpDetails details) {
    unawaited(
      _openMenu(
        details.globalPosition,
        fromLongPress: false,
        initialMousePosition: details.kind == PointerDeviceKind.mouse
            ? details.globalPosition
            : null,
      ),
    );
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    unawaited(_openMenu(details.globalPosition, fromLongPress: true));
  }

  Future<void> _openMenu(
    Offset globalPosition, {
    required bool fromLongPress,
    Offset? initialMousePosition,
  }) async {
    if (!attached || !_context.mounted || _menuDismissal != null || !hasSize) {
      return;
    }
    final labels = _elementActionLabelsFor(_context);
    final entries = [
      for (final action in _ElementAction.values)
        UnifiedMenuEntry<VoidCallback>.action(
          value: () {
            if (_context.mounted) {
              unawaited(
                _onAction(_context, action, labels['copied_to_clipboard']!),
              );
            }
          },
          label: labels[action.labelKey]!,
          icon: action.icon,
        ),
    ];
    final pressedAlpha = appPressedTint(_colorScheme).a;
    final hoverAlpha = appHoverTint(_colorScheme).a;
    final hoverRatio = pressedAlpha > 0 ? hoverAlpha / pressedAlpha : 0.0;
    final openedFromHover = !fromLongPress && _hovered;
    final openStartOpacity = fromLongPress
        ? 1.0
        : openedFromHover
        ? hoverRatio
        : 0.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(_context);
    var dismissing = false;
    var closeStartOpacity = 1.0;
    var closeEndOpacity = 0.0;

    final dismissal = ValueNotifier(false);
    _menuDismissal = dismissal;
    final releaseHoverLock = MarqueePauseScope.holdForContextMenu(_context);
    _holdingHoverHandoff = false;
    _menuOpacity = reduceMotion ? 1.0 : openStartOpacity;
    markNeedsPaint();

    final VoidCallback? action;
    try {
      action = await showUnifiedContextMenu<VoidCallback>(
        context: _context,
        globalPosition: globalPosition,
        globalAnchorRect: MatrixUtils.transformRect(
          getTransformTo(null),
          Offset.zero & size,
        ),
        entries: entries,
        dismissOn: dismissal,
        initialMousePosition: initialMousePosition,
        onHighlightDismissStart: (pointerInsideItem) {
          dismissing = true;
          closeStartOpacity = _menuOpacity;
          closeEndOpacity = pointerInsideItem ? hoverRatio : 0.0;
        },
        highlightedItem: (
          context: _context,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_borderRadius),
          ),
          onFade: (progress) {
            if (!attached) return;
            final next = dismissing
                ? closeEndOpacity +
                      (closeStartOpacity - closeEndOpacity) * progress
                : openStartOpacity + (1.0 - openStartOpacity) * progress;
            if (_menuOpacity != next) {
              _menuOpacity = next;
              markNeedsPaint();
            }
          },
        ),
      );
    } finally {
      releaseHoverLock();
      dismissal.dispose();
      _menuDismissal = null;
      if (attached) {
        if (closeEndOpacity > 0 && !_hovered) {
          _holdingHoverHandoff = true;
          _menuOpacity = closeEndOpacity;
          markNeedsPaint();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!attached || !_holdingHoverHandoff) return;
            SchedulerBinding.instance.scheduleFrame();
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (attached && _holdingHoverHandoff) {
                _holdingHoverHandoff = false;
                _menuOpacity = 0.0;
                markNeedsPaint();
              }
            });
          });
        } else {
          _holdingHoverHandoff = false;
          if (_menuOpacity != 0.0) {
            _menuOpacity = 0.0;
            markNeedsPaint();
          }
        }
      }
    }
    if (attached && _context.mounted && _value.isNotEmpty) action?.call();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!_pressed && !_hovered && _menuOpacity <= 0) return;
    final pressedTint = appPressedTint(_colorScheme);
    final hoverTint = appHoverTint(_colorScheme);
    final targetAlpha = _pressed
        ? pressedTint.a
        : math.max(
            pressedTint.a * _menuOpacity,
            _hovered ? hoverTint.a : 0.0,
          );
    if (targetAlpha <= 0) return;
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(offset & size, Radius.circular(_borderRadius)),
      Paint()..color = pressedTint.withValues(alpha: targetAlpha),
    );
  }
}

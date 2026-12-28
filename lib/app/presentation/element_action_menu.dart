import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/logging/app_log_service.dart';
import '../../core/widgets/app_buttons.dart' show appHoverTint, appPressedTint;
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/app_tap_highlight.dart';
import '../../core/widgets/library_like_cards.dart'
    show LibraryLikeElementKind, WorkCardThemeScope;
import '../../core/widgets/marquee_text.dart' show MarqueePauseScope;
import '../../core/widgets/unified_popup_menu.dart';
import '../../features/asmr/application/asmr_library_controller.dart';
import '../../features/asmr/presentation/asmr_providers.dart';
import '../localization/app_language_en.dart';
import '../localization/app_language_ja.dart';
import '../localization/app_language_zh.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';

export '../../core/widgets/library_like_cards.dart'
    show LibraryLikeElementKind;

typedef ElementSearch =
    Future<void> Function(
      BuildContext context,
      String query, {
      required bool online,
    });

class ElementSearchScope extends InheritedWidget {
  const ElementSearchScope({
    super.key,
    required this.open,
    required super.child,
  });

  final ElementSearch open;

  static ElementSearch of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ElementSearchScope>()!.open;

  @override
  bool updateShouldNotify(ElementSearchScope oldWidget) =>
      open != oldWidget.open;
}

enum _ElementAction {
  onlineSearch('element_online_search', Icons.travel_explore_rounded),
  localSearch('element_local_search', Icons.search_rounded),
  copy('element_copy', Icons.content_copy_rounded);

  const _ElementAction(this.labelKey, this.icon);
  final String labelKey;
  final IconData icon;
}

const Object _elementInterestFeedbackGroup = 'element-interest-preference';

AsmrInterestKind? _asmrInterestKindFor(LibraryLikeElementKind kind) =>
    switch (kind) {
      LibraryLikeElementKind.tag => AsmrInterestKind.tag,
      LibraryLikeElementKind.voiceActor => AsmrInterestKind.voiceActor,
      LibraryLikeElementKind.circle => AsmrInterestKind.circle,
      LibraryLikeElementKind.other => null,
    };

AsmrLibraryController? _asmrControllerOf(BuildContext context) {
  if (context.findAncestorWidgetOfExactType<ProviderScope>() == null &&
      context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() ==
          null) {
    return null;
  }
  return ProviderScope.containerOf(
    context,
    listen: false,
  ).read(asmrLibraryControllerProvider);
}

class ElementActionMenu extends StatelessWidget {
  const ElementActionMenu({
    super.key,
    required this.value,
    required this.onCopy,
    required this.child,
    this.kind = LibraryLikeElementKind.other,
    this.shape,
    this.primaryClickable = false,
  }) : _isWorkCard = false;

  const ElementActionMenu.workCard(
    this.value,
    this.child, {
    super.key,
    this.kind = LibraryLikeElementKind.other,
  }) : onCopy = null,
       shape = null,
       primaryClickable = false,
       _isWorkCard = true;

  final bool primaryClickable;
  final String value;
  final LibraryLikeElementKind kind;
  final VoidCallback? onCopy;
  final Widget child;
  final ShapeBorder? shape;
  final bool _isWorkCard;

  Future<void> _runAction(
    BuildContext context,
    _ElementAction action,
    String copiedLabel,
  ) async {
    if (action == _ElementAction.copy) {
      if (onCopy case final copy?) {
        copy();
      } else {
        final failedLabel = _labelFor(
          _elementActionLabelsFor(context),
          'operation_failed_retry',
        );
        try {
          await Clipboard.setData(ClipboardData(text: value));
          if (!context.mounted) return;
          showAppSnackBar(
            context,
            copiedLabel.replaceAll('{value}', value),
            icon: Icons.content_copy_rounded,
          );
        } catch (error, stackTrace) {
          AppLogService.warning(
            'element_action_clipboard_copy_failed',
            error: error,
            stackTrace: stackTrace,
          );
          if (!context.mounted) return;
          showAppSnackBar(
            context,
            failedLabel,
            tone: AppFeedbackTone.warning,
          );
        }
      }
      return;
    }
    await ElementSearchScope.of(context)(
      context,
      value,
      online: action == _ElementAction.onlineSearch,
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
        kind: kind,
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
        shape ??
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
    final content = theme.platform == TargetPlatform.windows
        ? MouseRegion(
            cursor: primaryClickable
                ? SystemMouseCursors.click
                : SystemMouseCursors.contextMenu,
            child: child,
          )
        : child;
    return UnifiedContextMenuRegion(
      key: ValueKey(value),
      shape: resolvedShape,
      skipTraversal: true,
      openOnAndroidLongPress: true,
      anchorToItemCorners: true,
      buildEntries: () =>
          _elementEntries(context, labels, value, kind, _runAction),
      child: content,
    );
  }
}

Future<void> _applyInterestPreferenceWithUndo({
  required BuildContext context,
  required AsmrLibraryController controller,
  required AsmrInterestKind kind,
  required String value,
  required bool targetInterested,
  required bool targetExcluded,
  required String messageKey,
  required IconData icon,
  required Map<String, String> labels,
}) async {
  // Capture the enclosing Scaffold context (which stays inside Overlay and
  // survives if removing an interest on the "My" page immediately unmounts
  // this chip).
  final feedbackContext = Scaffold.maybeOf(context)?.context ?? context;
  try {
    final previous = await controller.setInterestPreferenceByName(
      kind,
      value,
      interested: targetInterested,
      excluded: targetExcluded,
    );
    if (!feedbackContext.mounted) return;
    showAppSnackBar(
      feedbackContext,
      _labelFor(labels, messageKey).replaceAll('{value}', value),
      icon: icon,
      actionLabel: _labelFor(labels, 'undo'),
      isUndoAction: true,
      replacementGroup: _elementInterestFeedbackGroup,
      onAction: () {
        unawaited(() async {
          try {
            await controller.setInterestPreferenceByName(
              kind,
              value,
              interested: previous.interested,
              excluded: previous.excluded,
            );
          } catch (error, stackTrace) {
            AppLogService.error(
              'element_interest_undo_failed kind=${kind.name}',
              error: error,
              stackTrace: stackTrace,
            );
            if (feedbackContext.mounted) {
              showAppSnackBar(
                feedbackContext,
                _labelFor(labels, 'operation_failed'),
                tone: AppFeedbackTone.destructive,
                icon: Icons.error_outline_rounded,
              );
            }
          }
        }());
      },
    );
  } catch (error, stackTrace) {
    AppLogService.error(
      'element_interest_update_failed kind=${kind.name}',
      error: error,
      stackTrace: stackTrace,
    );
    if (feedbackContext.mounted) {
      showAppSnackBar(
        feedbackContext,
        _labelFor(labels, 'operation_failed'),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
      );
    }
  }
}

List<UnifiedMenuEntry<VoidCallback>> _elementEntries(
  BuildContext context,
  Map<String, String> labels,
  String value,
  LibraryLikeElementKind kind,
  _RunElementAction run,
) {
  final entries = <UnifiedMenuEntry<VoidCallback>>[
    for (final action in _ElementAction.values)
      UnifiedMenuEntry.action(
        value: () {
          if (context.mounted) {
            unawaited(
              run(context, action, _labelFor(labels, 'copied_to_clipboard')),
            );
          }
        },
        label: _labelFor(labels, action.labelKey),
        icon: action.icon,
      ),
  ];
  final interestKind = _asmrInterestKindFor(kind);
  final controller = interestKind == null ? null : _asmrControllerOf(context);
  if (interestKind != null && controller != null) {
    final status = controller.interestStatusForName(interestKind, value);
    final nextInterested = !status.interested;
    final nextExcluded = !status.excluded;
    final interestIcon = nextInterested
        ? Icons.favorite_border_rounded
        : Icons.favorite_rounded;
    final disinterestIcon = nextExcluded
        ? Icons.block_rounded
        : Icons.remove_circle_outline_rounded;
    entries.add(const UnifiedMenuEntry.divider());
    if (!status.autoSelected) {
      entries.add(
        UnifiedMenuEntry.action(
          value: () {
            if (context.mounted) {
              unawaited(
                _applyInterestPreferenceWithUndo(
                  context: context,
                  controller: controller,
                  kind: interestKind,
                  value: value,
                  targetInterested: nextInterested,
                  targetExcluded: nextInterested ? false : status.excluded,
                  messageKey: nextInterested
                      ? 'element_added_interest'
                      : 'element_removed_interest',
                  icon: interestIcon,
                  labels: labels,
                ),
              );
            }
          },
          label: _labelFor(
            labels,
            nextInterested
                ? 'element_add_interest'
                : 'element_remove_interest',
          ),
          icon: interestIcon,
        ),
      );
    }
    entries.add(
      UnifiedMenuEntry.action(
        value: () {
          if (context.mounted) {
            unawaited(
              _applyInterestPreferenceWithUndo(
                context: context,
                controller: controller,
                kind: interestKind,
                value: value,
                targetInterested: nextExcluded ? false : status.interested,
                targetExcluded: nextExcluded,
                messageKey: nextExcluded
                    ? 'element_added_disinterest'
                    : 'element_removed_disinterest',
                icon: disinterestIcon,
                labels: labels,
              ),
            );
          }
        },
        label: _labelFor(
          labels,
          nextExcluded
              ? 'element_add_disinterest'
              : 'element_remove_disinterest',
        ),
        icon: disinterestIcon,
      ),
    );
  }
  return entries;
}

String _labelFor(Map<String, String> labels, String key) =>
    labels[key] ?? appLanguageEn[key] ?? key;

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
    required this.kind,
    required this.platform,
    required this.colorScheme,
    required this.borderRadius,
    required this.onAction,
    required super.child,
  });

  final String value;
  final LibraryLikeElementKind kind;
  final TargetPlatform platform;
  final ColorScheme colorScheme;
  final double borderRadius;
  final _RunElementAction onAction;

  @override
  _RenderWorkCardElementAction createRenderObject(BuildContext context) =>
      _RenderWorkCardElementAction(
        context: context,
        value: value,
        kind: kind,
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
      kind: kind,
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
    required LibraryLikeElementKind kind,
    required TargetPlatform platform,
    required ColorScheme colorScheme,
    required double borderRadius,
    required _RunElementAction onAction,
  }) : _context = context,
       _value = value,
       _kind = kind,
       _platform = platform,
       _colorScheme = colorScheme,
       _borderRadius = borderRadius,
       _onAction = onAction;

  BuildContext _context;
  String _value;
  LibraryLikeElementKind _kind;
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
    required LibraryLikeElementKind kind,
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
    _kind = kind;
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
      if (event.buttons == kSecondaryMouseButton) {
        final tap = _tapRecognizer ??= TapGestureRecognizer()
          ..onSecondaryTapUp = _handleSecondaryTapUp;
        tap.addPointer(event);
        return;
      }
      // Primary mouse clicks open the parent work card rather than the element
      // context menu; on Windows, touch/stylus long-press also belongs to the
      // parent work card selection gesture rather than opening the element menu.
      if (event.buttons != kPrimaryButton) return;
      if (_platform == TargetPlatform.windows) return;
      if (event.kind != PointerDeviceKind.touch &&
          event.kind != PointerDeviceKind.stylus &&
          event.kind != PointerDeviceKind.invertedStylus) {
        return;
      }
      final longPress = _longPressRecognizer ??= LongPressGestureRecognizer()
        ..onLongPressStart = _handleLongPressStart;
      longPress.addPointer(event);
      if (_pointer != null) return;
      _minimumTouchFeedback?.cancel();
      _minimumTouchFeedback = null;
      _pointer = event.pointer;
      _touchOrigin = event.position;
      _minimumTouchFeedback = Timer(kAppQuickTapFeedback, () {
        _minimumTouchFeedback = null;
        if (_pointer == null) _clearPress();
      });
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
    final entries = _elementEntries(_context, labels, _value, _kind, _onAction);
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
    _clearPress();
    var closeEndOpacity = 0.0;

    final dismissal = ValueNotifier(false);
    _menuDismissal = dismissal;
    final releaseHoverLock = MarqueePauseScope.holdForContextMenu(_context);
    _holdingHoverHandoff = false;
    _menuOpacity = reduceMotion ? 0.0 : openStartOpacity;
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
          closeEndOpacity = pointerInsideItem ? hoverRatio : 0.0;
          return closeEndOpacity;
        },
        highlightedItem: (
          initialOpacity: openStartOpacity,
          secondaryTap: !fromLongPress,
          context: _context,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_borderRadius),
          ),
          onFade: (opacity) {
            if (!attached || _menuOpacity == opacity) return;
            _menuOpacity = opacity;
            markNeedsPaint();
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
        : math.max(pressedTint.a * _menuOpacity, _hovered ? hoverTint.a : 0.0);
    if (targetAlpha <= 0) return;
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(offset & size, Radius.circular(_borderRadius)),
      Paint()..color = pressedTint.withValues(alpha: targetAlpha),
    );
  }
}

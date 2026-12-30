import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_interaction_feedback.dart';
import '../ui/undoable_removal_service.dart';
import '../ui/ui_operation_service.dart';
import '../ui/ui_interaction_coordinator.dart';
import '../logging/app_log_service.dart';
import 'app_buttons.dart';
import 'app_glass_surface.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'mobile_overlay_inset.dart';

export 'app_interaction_feedback.dart';

enum AppFeedbackTone { info, success, warning, destructive }

enum AppFeedbackDismissReason { timeout, action, swipe, replaced, updated }

const Duration kUndoableRemovalFeedbackDuration = Duration(seconds: 5);
const String _undoableRemovalFeedbackGroup = 'undoable-removal';

class _FeedbackPayload {
  const _FeedbackPayload({
    required this.message,
    required this.tone,
    this.title,
    this.icon,
    this.iconWidget,
    this.iconColor,
    required this.duration,
    this.actionIcon,
    this.actionLabel,
    this.onAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.showProgress = false,
    this.showCountdown = false,
    this.isUndoAction = false,
  });

  final String message;
  final AppFeedbackTone tone;
  final String? title;
  final IconData? icon;
  final Widget? iconWidget;
  final Color? iconColor;
  final Duration? duration;
  final IconData? actionIcon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;
  final bool showProgress;
  final bool showCountdown;
  final bool isUndoAction;

  IconData get resolvedIcon => icon ?? _defaultIconForTone(tone);

  _FeedbackPayload withMessage(String nextMessage) => _FeedbackPayload(
    message: nextMessage,
    tone: tone,
    title: title,
    icon: icon,
    iconWidget: iconWidget,
    iconColor: iconColor,
    duration: duration,
    actionIcon: actionIcon,
    actionLabel: actionLabel,
    onAction: onAction,
    secondaryActionLabel: secondaryActionLabel,
    onSecondaryAction: onSecondaryAction,
    showProgress: showProgress,
    showCountdown: showCountdown,
    isUndoAction: isUndoAction,
  );
}

class _FeedbackData {
  const _FeedbackData({
    required this.payload,
    required this.context,
    required this.route,
    required this.dismissKey,
  });

  final _FeedbackPayload payload;
  final BuildContext context;
  final ModalRoute<dynamic>? route;
  final Object dismissKey;

  String get message => payload.message;

  _FeedbackData withMessage(String nextMessage) => _FeedbackData(
    payload: payload.withMessage(nextMessage),
    context: context,
    route: route,
    dismissKey: dismissKey,
  );
}

final _feedbackController = _AppFeedbackOverlayController();

class _ActiveFeedback {
  _ActiveFeedback({
    required this.entry,
    required this.overlay,
    required this.data,
    required this.animationKey,
    required this.dismiss,
    required this.replacementGroup,
    required this.replacementOwner,
    required this.onDismissed,
  });

  final OverlayEntry entry;
  final OverlayState overlay;
  final ValueNotifier<_FeedbackData> data;
  final GlobalKey<_FeedbackAnimationWrapperState> animationKey;
  final ValueChanged<AppFeedbackDismissReason> dismiss;
  Object? replacementGroup;
  Object? replacementOwner;
  ValueChanged<AppFeedbackDismissReason>? onDismissed;

  void resetDuration() =>
      animationKey.currentState?.resetDuration(data.value.payload);
}

class _QueuedFeedback {
  const _QueuedFeedback({
    required this.overlay,
    required this.context,
    required this.payload,
    this.replacementGroup,
    this.replacementOwner,
    this.onDismissed,
    required this.provideHapticFeedback,
  });

  final OverlayState overlay;
  final BuildContext context;
  final _FeedbackPayload payload;
  final Object? replacementGroup;
  final Object? replacementOwner;
  final ValueChanged<AppFeedbackDismissReason>? onDismissed;
  final bool provideHapticFeedback;
}

class _AppFeedbackOverlayController {
  _ActiveFeedback? _active;
  _QueuedFeedback? _queued;

  void dismissOwner(Object owner) {
    if (identical(_queued?.replacementOwner, owner)) {
      _queued = null;
    }
    final active = _active;
    if (active != null && identical(active.replacementOwner, owner)) {
      active.dismiss(AppFeedbackDismissReason.replaced);
    }
  }

  bool updateUndoFeedback({
    required OverlayState overlay,
    required UndoableRemovalService owner,
    required String message,
  }) {
    final active = _active;
    if (active == null ||
        !active.entry.mounted ||
        active.replacementGroup != _undoableRemovalFeedbackGroup ||
        !identical(active.replacementOwner, owner) ||
        active.overlay != overlay) {
      return false;
    }
    final data = active.data.value;
    if (data.message != message) active.data.value = data.withMessage(message);
    active.resetDuration();
    return true;
  }

  void show(
    BuildContext context,
    _FeedbackPayload payload, {
    Object? replacementGroup,
    Object? replacementOwner,
    ValueChanged<AppFeedbackDismissReason>? onDismissed,
    required bool provideHapticFeedback,
    OverlayState? explicitOverlay,
  }) {
    final overlay =
        explicitOverlay ??
        MobileOverlayInset.menuOverlayOf(context) ??
        Overlay.of(context);
    final active = _active;
    final activeOwner = active?.replacementOwner;
    final undoBannerActive =
        active != null &&
        active.entry.mounted &&
        active.replacementGroup == _undoableRemovalFeedbackGroup &&
        (activeOwner is! UndoableRemovalService ||
            activeOwner.state.pendingCount > 0);
    if (undoBannerActive && replacementGroup != _undoableRemovalFeedbackGroup) {
      final previous = _queued;
      _queued = _QueuedFeedback(
        overlay: overlay,
        context: context,
        payload: payload,
        replacementGroup: replacementGroup,
        replacementOwner: replacementOwner,
        onDismissed: onDismissed,
        provideHapticFeedback: provideHapticFeedback,
      );
      previous?.onDismissed?.call(AppFeedbackDismissReason.replaced);
      return;
    }

    final route = readAppRoute(context);
    if (provideHapticFeedback) {
      unawaited(
        AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
      );
    }

    // Once undo is no longer blocking, the newest ordinary request supersedes
    // any older ordinary feedback that was waiting for it.
    final superseded = replacementGroup == _undoableRemovalFeedbackGroup
        ? null
        : _queued;
    if (superseded != null) _queued = null;

    final replacementReason =
        replacementGroup != null &&
            replacementGroup == active?.replacementGroup &&
            identical(replacementOwner, active?.replacementOwner)
        ? AppFeedbackDismissReason.updated
        : AppFeedbackDismissReason.replaced;

    if (active != null && active.entry.mounted && active.overlay == overlay) {
      final previousOnDismissed = active.onDismissed;
      active
        ..replacementGroup = replacementGroup
        ..replacementOwner = replacementOwner
        ..onDismissed = onDismissed;
      active.data.value = _FeedbackData(
        payload: payload,
        context: context,
        route: route,
        dismissKey: active.data.value.dismissKey,
      );
      active.resetDuration();
      previousOnDismissed?.call(replacementReason);
    } else {
      // Switch ownership before dismissal invokes application callbacks.
      _active = _insertFeedback(
        overlay,
        _FeedbackData(
          payload: payload,
          context: context,
          route: route,
          dismissKey: Object(),
        ),
        replacementGroup: replacementGroup,
        replacementOwner: replacementOwner,
        onDismissed: onDismissed,
        onFinishDismissal: _finishDismissal,
      );
      active?.dismiss(replacementReason);
    }
    superseded?.onDismissed?.call(AppFeedbackDismissReason.replaced);
  }

  void _finishDismissal(
    _ActiveFeedback feedback,
    AppFeedbackDismissReason reason,
  ) {
    final wasActive = identical(_active, feedback);
    if (wasActive) _active = null;
    feedback.onDismissed?.call(reason);
    if (!wasActive ||
        feedback.replacementGroup != _undoableRemovalFeedbackGroup ||
        _active != null) {
      return;
    }
    final queued = _queued;
    if (queued == null) return;
    _queued = null;
    if (queued.overlay.mounted) {
      show(
        queued.context.mounted ? queued.context : queued.overlay.context,
        queued.payload,
        replacementGroup: queued.replacementGroup,
        replacementOwner: queued.replacementOwner,
        onDismissed: queued.onDismissed,
        provideHapticFeedback: queued.provideHapticFeedback,
        explicitOverlay: queued.overlay,
      );
    } else {
      queued.onDismissed?.call(AppFeedbackDismissReason.replaced);
    }
  }
}

OverlayState? _resolveFallbackOverlay(
  BuildContext context,
  OverlayState? explicitOverlay,
) =>
    explicitOverlay ??
    Overlay.maybeOf(context, rootOverlay: true) ??
    MobileOverlayInset.menuOverlayOf(context) ??
    Overlay.maybeOf(context);

void _showDestructiveFailureFeedback(
  BuildContext? context,
  String failureMessage, {
  OverlayState? explicitOverlay,
  OverlayState? fallbackOverlay,
}) {
  if (context != null && context.mounted && explicitOverlay == null) {
    showAppSnackBar(
      context,
      failureMessage,
      tone: AppFeedbackTone.destructive,
      icon: Icons.error_outline_rounded,
    );
    return;
  }
  if (fallbackOverlay != null && fallbackOverlay.mounted) {
    _feedbackController.show(
      context != null && context.mounted ? context : fallbackOverlay.context,
      _FeedbackPayload(
        message: failureMessage,
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
        duration: const Duration(seconds: 5),
        showCountdown: true,
      ),
      provideHapticFeedback: true,
      explicitOverlay: fallbackOverlay,
    );
  }
}

void showAppSnackBar(
  BuildContext context,
  String message, {
  AppFeedbackTone tone = AppFeedbackTone.info,
  String? title,
  IconData? icon,
  Widget? iconWidget,
  Color? iconColor,
  Duration? duration,
  IconData? actionIcon,
  String? actionLabel,
  VoidCallback? onAction,
  String? secondaryActionLabel,
  VoidCallback? onSecondaryAction,
  Object? replacementGroup,
  Object? replacementOwner,
  ValueChanged<AppFeedbackDismissReason>? onDismissed,
  bool? provideHapticFeedback,
  bool? showCountdown,
  bool isUndoAction = false,
}) {
  _feedbackController.show(
    context,
    _FeedbackPayload(
      message: message,
      tone: tone,
      title: title,
      icon: icon,
      iconWidget: iconWidget,
      iconColor: iconColor,
      duration: isUndoAction
          ? kUndoableRemovalFeedbackDuration
          : duration ??
                (tone == AppFeedbackTone.destructive
                    ? const Duration(seconds: 5)
                    : const Duration(seconds: 2)),
      actionIcon: actionIcon,
      actionLabel: actionLabel,
      onAction: onAction,
      secondaryActionLabel: secondaryActionLabel,
      onSecondaryAction: onSecondaryAction,
      showCountdown:
          isUndoAction ||
          (showCountdown ?? (tone == AppFeedbackTone.destructive)),
      isUndoAction: isUndoAction,
    ),
    replacementGroup: replacementGroup,
    replacementOwner: replacementOwner,
    onDismissed: onDismissed,
    provideHapticFeedback:
        provideHapticFeedback ??
        (!isUndoAction &&
            (tone == AppFeedbackTone.warning ||
                tone == AppFeedbackTone.destructive)),
  );
}

VoidCallback showAppProgressFeedback(
  BuildContext context,
  String message, {
  String? title,
  IconData? icon,
}) {
  final owner = Object();
  _feedbackController.show(
    context,
    _FeedbackPayload(
      message: message,
      tone: AppFeedbackTone.info,
      title: title,
      icon: icon,
      duration: null,
      showProgress: true,
    ),
    replacementOwner: owner,
    provideHapticFeedback: false,
  );
  return () => _feedbackController.dismissOwner(owner);
}

/// Binds page-owned operation feedback to the shared title-bar overlay.
class AppOperationFeedback extends StatefulWidget {
  const AppOperationFeedback({
    super.key,
    required this.message,
    this.title,
    this.icon = Icons.error_outline_rounded,
    this.tone = AppFeedbackTone.destructive,
    this.actionLabel,
    this.onAction,
    this.active = true,
    this.persistent = false,
    this.routeScoped = true,
  });

  final String message;
  final String? title;
  final IconData icon;
  final AppFeedbackTone tone;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool active;
  final bool persistent;
  final bool routeScoped;

  @override
  State<AppOperationFeedback> createState() => _AppOperationFeedbackState();
}

class _AppOperationFeedbackState extends State<AppOperationFeedback> {
  final _owner = Object();
  Object? _presentation;
  bool _scheduled = false;
  bool _active = false;

  void _dismiss() => _feedbackController.dismissOwner(_owner);

  @override
  void dispose() {
    // Overlay changes must run outside the page's build/disposal traversal.
    scheduleMicrotask(_dismiss);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _active =
        widget.active &&
        (!widget.routeScoped ||
            (TickerMode.valuesOf(context).enabled &&
                ModalRoute.isCurrentOf(context) != false));
    final presentation = (
      _active,
      widget.message,
      widget.title,
      widget.icon,
      widget.tone,
      widget.actionLabel,
      widget.onAction != null,
      widget.persistent,
    );
    if (_presentation != presentation) {
      _presentation = presentation;
      if (!_scheduled) {
        _scheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scheduled = false;
          if (!mounted) return;
          if (!_active) {
            _dismiss();
            return;
          }
          _feedbackController.show(
            context,
            _FeedbackPayload(
              message: widget.message,
              title: widget.title,
              tone: widget.tone,
              icon: widget.icon,
              duration: widget.persistent ? null : const Duration(seconds: 6),
              actionLabel:
                  widget.actionLabel ??
                  (widget.onAction == null
                      ? null
                      : MaterialLocalizations.of(
                          context,
                        ).refreshIndicatorSemanticLabel),
              onAction: widget.onAction == null
                  ? null
                  : () => widget.onAction?.call(),
            ),
            replacementGroup: _owner,
            replacementOwner: _owner,
            provideHapticFeedback: false,
          );
        });
      }
    }
    return const SizedBox.shrink();
  }
}

Future<bool> showUndoableRemovalFeedback(
  BuildContext context, {
  required UndoableRemovalService service,
  required UndoableRemovalAction action,
  required String message,
  required String Function(int count) batchMessage,
  required String undoLabel,
  required String failureMessage,
  String? undoFailureMessage,
  IconData icon = Icons.delete_outline_rounded,
  OverlayState? overlay,
}) async {
  final fallbackOverlay = _resolveFallbackOverlay(context, overlay);
  final staged = await service.stage(action);
  if (!staged) {
    _showDestructiveFailureFeedback(
      context.mounted ? context : null,
      failureMessage,
      explicitOverlay: overlay,
      fallbackOverlay: fallbackOverlay,
    );
    return false;
  }
  if (context.mounted) {
    _showPendingUndoableRemovalOnOverlay(
      context,
      explicitOverlay: overlay,
      service: service,
      message: message,
      batchMessage: batchMessage,
      undoLabel: undoLabel,
      failureMessage: failureMessage,
      undoFailureMessage: undoFailureMessage,
      icon: icon,
    );
    return true;
  }
  if (fallbackOverlay != null && fallbackOverlay.mounted) {
    _showPendingUndoableRemovalOnOverlay(
      fallbackOverlay.context,
      explicitOverlay: fallbackOverlay,
      service: service,
      message: message,
      batchMessage: batchMessage,
      undoLabel: undoLabel,
      failureMessage: failureMessage,
      undoFailureMessage: undoFailureMessage,
      icon: icon,
    );
    return true;
  }
  await service.commitPending();
  return true;
}

void showPendingUndoableRemovalFeedback(
  BuildContext context, {
  required UndoableRemovalService service,
  required String message,
  required String Function(int count) batchMessage,
  required String undoLabel,
  required String failureMessage,
  IconData icon = Icons.delete_outline_rounded,
}) {
  _showPendingUndoableRemovalOnOverlay(
    context,
    service: service,
    message: message,
    batchMessage: batchMessage,
    undoLabel: undoLabel,
    failureMessage: failureMessage,
    icon: icon,
  );
}

void _showPendingUndoableRemovalOnOverlay(
  BuildContext context, {
  OverlayState? explicitOverlay,
  required UndoableRemovalService service,
  required String message,
  required String Function(int count) batchMessage,
  required String undoLabel,
  required String failureMessage,
  String? undoFailureMessage,
  IconData icon = Icons.delete_outline_rounded,
}) {
  final count = service.state.pendingCount;
  if (count == 0) return;
  final fallbackOverlay = _resolveFallbackOverlay(context, explicitOverlay);
  void showFailure([String? customMessage]) => _showDestructiveFailureFeedback(
    context,
    customMessage ?? failureMessage,
    explicitOverlay: explicitOverlay,
    fallbackOverlay: fallbackOverlay,
  );

  final targetOverlay =
      explicitOverlay ??
      MobileOverlayInset.menuOverlayOf(context) ??
      Overlay.of(context);
  final nextMessage = count == 1 ? message : batchMessage(count);
  if (_feedbackController.updateUndoFeedback(
    overlay: targetOverlay,
    owner: service,
    message: nextMessage,
  )) {
    return;
  }
  _feedbackController.show(
    context,
    _FeedbackPayload(
      message: nextMessage,
      tone: AppFeedbackTone.destructive,
      icon: icon,
      duration: kUndoableRemovalFeedbackDuration,
      actionLabel: undoLabel,
      onAction: () => unawaited(
        service.undoPending().then((failures) {
          if (failures > 0) showFailure(undoFailureMessage);
        }),
      ),
      showCountdown: true,
      isUndoAction: true,
    ),
    replacementGroup: _undoableRemovalFeedbackGroup,
    replacementOwner: service,
    provideHapticFeedback: false,
    explicitOverlay: targetOverlay,
    onDismissed: (reason) {
      if (reason == AppFeedbackDismissReason.action ||
          reason == AppFeedbackDismissReason.updated) {
        return;
      }
      unawaited(
        service.commitPending().then((failures) {
          if (failures > 0) showFailure();
        }),
      );
    },
  );
}

_ActiveFeedback _insertFeedback(
  OverlayState overlay,
  _FeedbackData data, {
  required Object? replacementGroup,
  required Object? replacementOwner,
  required ValueChanged<AppFeedbackDismissReason>? onDismissed,
  required void Function(_ActiveFeedback, AppFeedbackDismissReason)
  onFinishDismissal,
}) {
  final animationKey = GlobalKey<_FeedbackAnimationWrapperState>();
  final dataNotifier = ValueNotifier(data);

  late final OverlayEntry entry;
  late final _ActiveFeedback feedback;
  late final VoidCallback removeWhenUnmounted;
  var removed = false;
  var dismissed = false;
  void finishDismissal(AppFeedbackDismissReason reason) {
    if (dismissed) return;
    dismissed = true;
    onFinishDismissal(feedback, reason);
  }

  void removeEntry(AppFeedbackDismissReason reason) {
    if (removed) return;
    removed = true;
    finishDismissal(reason);
    dataNotifier.dispose();
    entry.removeListener(removeWhenUnmounted);
    entry.remove();
    entry.dispose();
  }

  void dismissEntry(AppFeedbackDismissReason reason) {
    if (removed || dismissed) return;
    // End the action/undo contract immediately; retain only its fading pixels.
    finishDismissal(reason);
    final state = animationKey.currentState;
    if (state == null) {
      removeEntry(reason);
    } else {
      state.dismiss(() => removeEntry(reason));
    }
  }

  removeWhenUnmounted = () {
    if (!entry.mounted) {
      // Overlay disposal also ends the undo window; finish outside teardown.
      scheduleMicrotask(() => removeEntry(AppFeedbackDismissReason.replaced));
    }
  };

  entry = OverlayEntry(
    builder: (overlayContext) {
      return ValueListenableBuilder<_FeedbackData>(
        valueListenable: dataNotifier,
        builder: (context, currentData, _) {
          final topPadding = MediaQuery.paddingOf(overlayContext).top;
          const headerPadding = AppPageHeaderMetrics.mainTabPadding;
          var headerTop = topPadding;
          var leftInset = headerPadding.left;
          var rightInset = headerPadding.right;
          if (currentData.context.mounted || currentData.route != null) {
            RenderBox? targetBox;
            var canvasTopPadding = topPadding;
            bool findCanvas(Element element) {
              final key = element.widget.key;
              if (key is ValueKey<String> && key.value == 'main_page_canvas') {
                final box = element.findRenderObject();
                if (box is RenderBox && box.hasSize) {
                  targetBox = box;
                  canvasTopPadding =
                      element
                          .getInheritedWidgetOfExactType<MediaQuery>()
                          ?.data
                          .padding
                          .top ??
                      canvasTopPadding;
                  return false;
                }
              }
              return true;
            }

            if (currentData.context.mounted) {
              currentData.context.visitAncestorElements(findCanvas);
            }
            if (targetBox == null) {
              // An action can remove its source row before the overlay lays out.
              // The captured route still provides the page canvas in that case.
              void visit(Element element) {
                if (targetBox != null) return;
                final widget = element.widget;
                if (widget is Offstage && widget.offstage) return;
                if (findCanvas(element)) element.visitChildren(visit);
              }

              final routeContext = currentData.route?.subtreeContext;
              if (routeContext is Element && routeContext.mounted) {
                visit(routeContext);
              }
            }
            final box = targetBox;
            final overlayBox = overlay.context.findRenderObject();
            if (box != null && overlayBox is RenderBox) {
              final origin = box.localToGlobal(
                Offset.zero,
                ancestor: overlayBox,
              );
              headerTop = origin.dy + canvasTopPadding;
              leftInset = origin.dx + headerPadding.left;
              rightInset =
                  overlayBox.size.width -
                  origin.dx -
                  box.size.width +
                  headerPadding.right;
            }
          }

          final currentPayload = currentData.payload;
          final hasIconAction =
              currentPayload.actionIcon != null &&
              currentPayload.onAction != null;
          final hasTextAction =
              !hasIconAction &&
              currentPayload.actionLabel != null &&
              currentPayload.actionLabel!.trim().isNotEmpty &&
              currentPayload.onAction != null;
          final hasAction = hasIconAction || hasTextAction;
          final hasSecondaryAction =
              currentPayload.secondaryActionLabel != null &&
              currentPayload.secondaryActionLabel!.trim().isNotEmpty &&
              currentPayload.onSecondaryAction != null;
          final hasAnyAction = hasAction || hasSecondaryAction;
          VoidCallback triggerAction(VoidCallback callback) => () {
            if (dismissed || !identical(dataNotifier.value, currentData)) {
              return;
            }
            dismissEntry(AppFeedbackDismissReason.action);
            callback();
          };

          final isClassic = AppDesignTokens.of(overlayContext).isClassicBarStyle;
          final classicHorizontalInset = isClassic ? 12.0 : null;
          final resolvedLeftInset = classicHorizontalInset != null
              ? leftInset - headerPadding.left + classicHorizontalInset
              : leftInset;
          final resolvedRightInset = classicHorizontalInset != null
              ? rightInset - headerPadding.right + classicHorizontalInset
              : rightInset;
          final topOffset = isClassic
              ? headerTop +
                    AppPageHeaderMetrics.classicPrimaryRowHeightFor(
                      Theme.of(overlayContext).platform,
                    ) +
                    AppSpacing.xs
              : headerTop +
                    headerPadding.top +
                    AppPageHeaderMetrics.secondRowOffset;

          return Positioned(
            top: topOffset,
            left: resolvedLeftInset,
            right: resolvedRightInset,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 500),
                child: _FeedbackAnimationWrapper(
                  key: animationKey,
                  payload: currentPayload,
                  transitionDuration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : AppInteractionEffects.of(context).feedbackEnterDuration,
                  reverseTransitionDuration:
                      MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : AppInteractionEffects.of(context).feedbackExitDuration,
                  effects: AppInteractionEffects.of(context),
                  onRemove: () =>
                      dismissEntry(AppFeedbackDismissReason.timeout),
                  builder:
                      (
                        remainingSeconds,
                        countdownFraction,
                        appearance,
                        onPauseChanged,
                      ) {
                        final isRemovalAction =
                            hasTextAction &&
                            currentPayload.isUndoAction &&
                            remainingSeconds != null;
                        final resolvedActionLabel = hasTextAction
                            ? (isRemovalAction
                                  ? '${currentPayload.actionLabel!} (${remainingSeconds}s)'
                                  : currentPayload.actionLabel!)
                            : null;
                        final baseButtonStyle = appCompactTextButtonStyle(
                          padding: EdgeInsets.symmetric(
                            horizontal: hasSecondaryAction ? 10 : 12,
                            vertical: 6,
                          ),
                        );
                        final tokens = AppDesignTokens.of(context);
                        final classicControlShape = RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            tokens.classicRadiusControl,
                          ),
                        );
                        final buttonStyle = isClassic
                            ? baseButtonStyle.copyWith(
                                shape: WidgetStatePropertyAll(
                                  classicControlShape,
                                ),
                              )
                            : baseButtonStyle;
                        final isWindows =
                            Theme.of(context).platform ==
                            TargetPlatform.windows;
                        final surfaceCard = Material(
                          color: Colors.transparent,
                          child: AppFeedbackSurface(
                            tone: currentPayload.tone,
                            icon: currentPayload.resolvedIcon,
                            iconWidget: currentPayload.iconWidget,
                            iconColor: currentPayload.iconColor,
                            title: currentPayload.title,
                            message: currentPayload.message,
                            appearance: appearance,
                            countdownFraction: countdownFraction,
                            remainingSeconds: hasAnyAction
                                ? null
                                : remainingSeconds,
                            padding: hasAnyAction
                                ? const EdgeInsets.fromLTRB(
                                    AppSpacing.sm,
                                    AppSpacing.xxs,
                                    AppSpacing.xxs,
                                    AppSpacing.xxs,
                                  )
                                : const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.sm,
                                    vertical: AppFeedbackSurface._verticalPadding,
                                  ),
                            trailing: hasAnyAction
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (hasSecondaryAction)
                                        TextButton(
                                          key: ValueKey((
                                            currentPayload.message,
                                                currentPayload
                                                    .secondaryActionLabel,
                                              )),
                                              style: buttonStyle,
                                              onPressed: triggerAction(
                                                currentPayload
                                                    .onSecondaryAction!,
                                              ),
                                              child: Text(
                                                currentPayload
                                                    .secondaryActionLabel!,
                                              ),
                                            ),
                                          if (hasIconAction)
                                            IconButton(
                                              key: ValueKey((
                                                currentPayload.message,
                                                currentPayload.actionIcon,
                                              )),
                                              style: appCompactIconButtonStyle(
                                                size: AppControlMetrics
                                                    .compactIconButtonSize,
                                                iconSize:
                                                    AppControlMetrics
                                                        .buttonIconSize,
                                                shape: isClassic
                                                    ? classicControlShape
                                                    : const CircleBorder(),
                                              ),
                                              tooltip:
                                                  currentPayload.actionLabel !=
                                                          null &&
                                                      currentPayload
                                                          .actionLabel!
                                                          .trim()
                                                          .isNotEmpty
                                                  ? currentPayload.actionLabel
                                                  : null,
                                              onPressed: triggerAction(
                                                currentPayload.onAction!,
                                              ),
                                              icon: Icon(
                                                currentPayload.actionIcon!,
                                                size:
                                                    AppDesignTokens
                                                        .opticalIconSize(
                                                          currentPayload
                                                              .actionIcon!,
                                                          18,
                                                        ),
                                              ),
                                            )
                                          else if (hasTextAction)
                                            TextButton(
                                              key: ValueKey((
                                                currentPayload.message,
                                                currentPayload.actionLabel,
                                              )),
                                              style: buttonStyle,
                                              onPressed: triggerAction(
                                                currentPayload.onAction!,
                                              ),
                                              child: Text(
                                                resolvedActionLabel!,
                                                style: const TextStyle(
                                                  fontFeatures: [
                                                    FontFeature
                                                        .tabularFigures(),
                                                  ],
                                                ),
                                              ),
                                            ),
                                        ],
                                      )
                                    : currentPayload.showProgress
                                    ? const SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : null,
                              ),
                            );
                        if (isWindows) {
                          return Dismissible(
                            key: ValueKey<Object>(currentData.dismissKey),
                            direction: DismissDirection.none,
                            child: surfaceCard,
                          );
                        }
                        return Dismissible(
                          key: ValueKey<Object>(currentData.dismissKey),
                          onDismissed: (_) =>
                              removeEntry(AppFeedbackDismissReason.swipe),
                          child: _VerticalSwipeDismissWrapper(
                            onDragActiveChanged: onPauseChanged,
                            onDismissed: () =>
                                dismissEntry(AppFeedbackDismissReason.swipe),
                            child: surfaceCard,
                          ),
                        );
                      },
                ),
              ),
            ),
          );
        },
      );
    },
  );

  feedback = _ActiveFeedback(
    entry: entry,
    overlay: overlay,
    data: dataNotifier,
    animationKey: animationKey,
    dismiss: dismissEntry,
    replacementGroup: replacementGroup,
    replacementOwner: replacementOwner,
    onDismissed: onDismissed,
  );
  overlay.insert(entry);
  entry.addListener(removeWhenUnmounted);
  return feedback;
}

class _FeedbackAnimationWrapper extends StatefulWidget {
  const _FeedbackAnimationWrapper({
    super.key,
    required this.builder,
    required this.payload,
    required this.transitionDuration,
    required this.reverseTransitionDuration,
    required this.effects,
    required this.onRemove,
  });

  final Widget Function(
    int? remainingSeconds,
    double? countdownFraction,
    Animation<double>? appearance,
    ValueChanged<bool> onPauseChanged,
  )
  builder;
  final _FeedbackPayload payload;
  final Duration transitionDuration;
  final Duration reverseTransitionDuration;
  final AppInteractionEffects effects;
  final VoidCallback onRemove;

  @override
  State<_FeedbackAnimationWrapper> createState() =>
      _FeedbackAnimationWrapperState();
}

class _FeedbackAnimationWrapperState extends State<_FeedbackAnimationWrapper>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;
  final FocusNode _focusNode = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
  );
  Timer? _expiryTimer;
  Timer? _countdownTimer;
  int? _remainingSeconds;
  int _totalSeconds = 1;
  Duration? _remainingDuration;
  final Stopwatch _activeDurationStopwatch = Stopwatch();
  bool _pausedByDrag = false;
  bool _pausedByFocus = false;
  bool get _isPaused =>
      !_currentPayload.isUndoAction && (_pausedByDrag || _pausedByFocus);
  late _FeedbackPayload _currentPayload;
  bool _dismissing = false;
  bool _tickerModeEnabled = true;
  bool _accessibleNavigation = false;
  VoidCallback? _onDismissed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: widget.transitionDuration,
      reverseDuration: widget.reverseTransitionDuration,
    )..addStatusListener(_handleAnimationStatus);
    _opacity = CurvedAnimation(
      parent: _controller,
      curve: widget.effects.overlayCurve,
      reverseCurve: widget.effects.overlayReverseCurve,
    );
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.26),
      end: Offset.zero,
    ).animate(_opacity);
    _scale = Tween<double>(begin: 0.94, end: 1).animate(_opacity);

    _controller.forward();
    _startDuration(widget.payload);
  }

  void _handleAnimationStatus(AnimationStatus status) {
    final interaction = UiInteractionCoordinator.instance;
    if (!_tickerModeEnabled || widget.transitionDuration == Duration.zero) {
      interaction.cancelInteraction(this);
      return;
    }
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.reverse) {
      // Catalog/metadata notifications must not rebuild the list beneath a
      // completion message while that message is fading.
      interaction.beginInteraction(this);
    } else {
      interaction.endInteraction(this);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _accessibleNavigation = MediaQuery.accessibleNavigationOf(context);
    _handleFocusPauseChanged(_focusNode.hasFocus);
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _handleAnimationStatus(_controller.status);
    if (!_tickerModeEnabled && _dismissing) {
      final onDismissed = _onDismissed;
      _onDismissed = null;
      if (onDismissed != null) scheduleMicrotask(onDismissed);
    }
  }

  @override
  void didUpdateWidget(covariant _FeedbackAnimationWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transitionDuration != widget.transitionDuration) {
      _controller.duration = widget.transitionDuration;
    }
    if (oldWidget.reverseTransitionDuration !=
        widget.reverseTransitionDuration) {
      _controller.reverseDuration = widget.reverseTransitionDuration;
      if (_dismissing && widget.reverseTransitionDuration == Duration.zero) {
        final onDismissed = _onDismissed;
        _onDismissed = null;
        if (onDismissed != null) scheduleMicrotask(onDismissed);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    // A backgrounded app may never receive the end of a touch drag.
    _updatePausedState(drag: false);
  }

  void _startDuration(_FeedbackPayload payload) {
    _currentPayload = payload;
    final duration = payload.duration;
    _expiryTimer?.cancel();
    _countdownTimer?.cancel();
    _activeDurationStopwatch
      ..stop()
      ..reset();
    _remainingDuration = duration;
    if (duration == null) {
      _remainingSeconds = null;
      return;
    }
    final totalSeconds = (duration.inMilliseconds / 1000).ceil();
    _totalSeconds = totalSeconds > 0 ? totalSeconds : 1;
    _remainingSeconds = _totalSeconds;
    _pausedByFocus = _accessibleNavigation && _focusNode.hasFocus;
    if (!_isPaused) {
      _scheduleActiveTimers(duration);
    }
  }

  void _syncRemainingSeconds(Duration remaining) {
    if (!_currentPayload.showCountdown || _totalSeconds <= 1 || !mounted) return;
    final next = (remaining.inMilliseconds / 1000)
        .ceil()
        .clamp(1, _totalSeconds);
    if (_remainingSeconds != next) {
      setState(() {
        _remainingSeconds = next;
      });
    }
  }

  void _scheduleActiveTimers(Duration remaining) {
    _expiryTimer?.cancel();
    _countdownTimer?.cancel();
    _activeDurationStopwatch
      ..reset()
      ..start();
    if (_currentPayload.showCountdown && _totalSeconds > 1) {
      void tickCountdown() {
        if (!mounted) return;
        final current = _remainingSeconds;
        if (current != null && current > 1) {
          setState(() {
            _remainingSeconds = current - 1;
          });
        }
      }

      final remainderMs = remaining.inMilliseconds % 1000;
      if (remainderMs > 0) {
        _countdownTimer = Timer(Duration(milliseconds: remainderMs), () {
          if (!mounted) return;
          tickCountdown();
          _countdownTimer = Timer.periodic(
            const Duration(seconds: 1),
            (_) => tickCountdown(),
          );
        });
      } else {
        _countdownTimer = Timer.periodic(
          const Duration(seconds: 1),
          (_) => tickCountdown(),
        );
      }
    }
    // Undo expires on its wall-clock deadline even if rendering is paused.
    _expiryTimer = Timer(remaining, () {
      if (mounted) widget.onRemove();
    });
  }

  void _updatePausedState({bool? drag, bool? focus}) {
    final wasPaused = _isPaused;
    if (drag != null) _pausedByDrag = drag;
    if (focus != null) _pausedByFocus = focus;
    final nowPaused = _isPaused;
    if (!mounted ||
        wasPaused == nowPaused ||
        _dismissing ||
        _remainingDuration == null) {
      return;
    }
    if (nowPaused) {
      _activeDurationStopwatch.stop();
      final elapsed = _activeDurationStopwatch.elapsed;
      final left = _remainingDuration! - elapsed;
      _remainingDuration = left > const Duration(milliseconds: 250)
          ? left
          : const Duration(milliseconds: 250);
      _expiryTimer?.cancel();
      _countdownTimer?.cancel();
      _syncRemainingSeconds(_remainingDuration!);
    } else {
      _syncRemainingSeconds(_remainingDuration!);
      _scheduleActiveTimers(_remainingDuration!);
    }
  }

  void _handlePauseChanged(bool paused) => _updatePausedState(drag: paused);

  void _handleFocusPauseChanged(bool hasFocus) {
    _updatePausedState(focus: _accessibleNavigation && hasFocus);
  }

  void resetDuration(_FeedbackPayload payload) {
    if (!mounted) return;
    _startDuration(payload);
    if (!_controller.isCompleted) {
      _controller.forward();
    }
    setState(() {});
  }

  void dismiss(VoidCallback onComplete) {
    if (_dismissing) return;
    _expiryTimer?.cancel();
    _countdownTimer?.cancel();
    if (widget.transitionDuration == Duration.zero ||
        widget.reverseTransitionDuration == Duration.zero ||
        !_tickerModeEnabled) {
      onComplete();
      return;
    }
    _onDismissed = onComplete;
    setState(() => _dismissing = true);
    _controller.reverse().then((_) {
      if (!mounted) return;
      final onDismissed = _onDismissed;
      _onDismissed = null;
      onDismissed?.call();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _expiryTimer?.cancel();
    _onDismissed = null;
    UiInteractionCoordinator.instance.cancelInteraction(this);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appearance = MediaQuery.disableAnimationsOf(context)
        ? null
        : _opacity;
    final remainingSeconds = _remainingSeconds;
    final countdownFraction =
        _currentPayload.showCountdown &&
            _totalSeconds > 0 &&
            remainingSeconds != null
        ? (remainingSeconds / _totalSeconds).clamp(0.0, 1.0)
        : null;
    final content = widget.builder(
      _currentPayload.showCountdown ? remainingSeconds : null,
      countdownFraction,
      appearance,
      _handlePauseChanged,
    );
    return IgnorePointer(
      ignoring: _dismissing,
      child: TapRegion(
        onTapOutside: (_) {
          if (_focusNode.hasFocus) {
            _focusNode.unfocus();
          }
        },
        child: ExcludeFocus(
          excluding: _dismissing,
          child: Focus(
            focusNode: _focusNode,
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: _handleFocusPauseChanged,
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.escape &&
                  _focusNode.hasFocus) {
                _focusNode.unfocus();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: ExcludeSemantics(
              excluding: _dismissing,
              child: appearance == null || !widget.effects.animateDecorativeScale
                  ? content
                  : SlideTransition(
                      position: _slide,
                      child: ScaleTransition(scale: _scale, child: content),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VerticalSwipeDismissWrapper extends StatefulWidget {
  const _VerticalSwipeDismissWrapper({
    required this.onDismissed,
    this.onDragActiveChanged,
    required this.child,
  });

  final VoidCallback onDismissed;
  final ValueChanged<bool>? onDragActiveChanged;
  final Widget child;

  @override
  State<_VerticalSwipeDismissWrapper> createState() =>
      _VerticalSwipeDismissWrapperState();
}

class _VerticalSwipeDismissWrapperState
    extends State<_VerticalSwipeDismissWrapper>
    with SingleTickerProviderStateMixin {
  late final AnimationController _resetController;
  Animation<double>? _resetAnimation;
  final ValueNotifier<double> _offsetY = ValueNotifier<double>(0);
  late final Animation<double> _dragOpacity = Animation<double>.fromValueListenable(
    _offsetY,
    transformer: (value) => (1.0 + value / 100.0).clamp(0.0, 1.0),
  );
  bool _isOffsetActive = false;
  bool _dragActive = false;

  @override
  void initState() {
    super.initState();
    _resetController =
        AnimationController(vsync: this, duration: kAppMotionFast)
          ..addListener(() {
            final animation = _resetAnimation;
            if (animation != null && mounted) {
              _setOffset(animation.value);
            }
          });
  }

  void _setOffset(double next) {
    if (_offsetY.value == next) return;
    _offsetY.value = next;
    final active = next != 0;
    if (active != _isOffsetActive && mounted) {
      setState(() => _isOffsetActive = active);
    }
  }

  @override
  void dispose() {
    if (_dragActive) {
      _dragActive = false;
      widget.onDragActiveChanged?.call(false);
    }
    _resetController.dispose();
    _offsetY.dispose();
    super.dispose();
  }

  void _handleDragStart(DragStartDetails _) {
    _dragActive = true;
    widget.onDragActiveChanged?.call(true);
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    _resetController.stop();
    _dragActive = true;
    widget.onDragActiveChanged?.call(true);
    final next = (_offsetY.value + details.delta.dy).clamp(-120.0, 0.0);
    _setOffset(next);
  }

  void _handleDragEnd(DragEndDetails details) {
    _dragActive = false;
    widget.onDragActiveChanged?.call(false);
    final velocity = details.velocity.pixelsPerSecond.dy;
    final currentOffset = _offsetY.value;
    if (currentOffset <= -28 || (currentOffset < 0 && velocity <= -350)) {
      widget.onDismissed();
      return;
    }
    if (currentOffset == 0) return;
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _setOffset(0);
      return;
    }
    _resetAnimation = Tween<double>(
      begin: currentOffset,
      end: 0,
    ).chain(CurveTween(curve: kAppSpringCurve)).animate(_resetController);
    _resetController.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final child = !_isOffsetActive
        ? widget.child
        : FadeTransition(
            opacity: _dragOpacity,
            child: ValueListenableBuilder<double>(
              valueListenable: _offsetY,
              child: widget.child,
              builder: (context, offsetY, innerChild) => Transform.translate(
                offset: Offset(0, offsetY),
                child: innerChild,
              ),
            ),
          );
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragStart: _handleDragStart,
      onVerticalDragUpdate: _handleDragUpdate,
      onVerticalDragEnd: _handleDragEnd,
      onVerticalDragCancel: () =>
          _handleDragEnd(DragEndDetails()),
      child: child,
    );
  }
}

class AppFeedbackSurface extends StatelessWidget {
  const AppFeedbackSurface({
    super.key,
    required this.tone,
    required this.icon,
    this.iconWidget,
    required this.message,
    this.remainingSeconds,
    this.countdownFraction,
    this.appearance,
    this.title,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(
      horizontal: AppSpacing.sm,
      vertical: _verticalPadding,
    ),
    this.borderRadius,
    this.iconColor,
  });

  static const double _iconChipSize = 24;
  static const double _verticalPadding =
      (AppPageHeaderMetrics.contentHeight - _iconChipSize) / 2;

  final AppFeedbackTone tone;
  final IconData icon;
  final Widget? iconWidget;
  final String message;
  final int? remainingSeconds;
  final double? countdownFraction;
  final Animation<double>? appearance;
  final String? title;
  final Widget? trailing;
  final EdgeInsets padding;
  final double? borderRadius;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final effects = AppInteractionEffects.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isClassic = tokens.isClassicBarStyle;
    final accent = iconColor ?? _accentColor(context, tone);
    final chipBackground = accent.withValues(alpha: 0.14);
    final resolvedBorderRadius =
        borderRadius ??
        (isClassic ? tokens.classicRadiusSurface : tokens.radiusCapsule);

    final surfaceColor = isClassic
        ? appFloatingSurfaceColor(cs)
        : appFloatingChromeColor(cs);

    final displayMessage = remainingSeconds != null
        ? '$message (${remainingSeconds}s)'
        : message;

    final iconChip = AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : tokens.motionFast,
      curve: Curves.easeOutCubic,
      width: _iconChipSize,
      height: _iconChipSize,
      decoration: BoxDecoration(
        color: chipBackground,
        shape: isClassic ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: isClassic
            ? BorderRadius.circular(tokens.classicRadiusControl)
            : null,
      ),
      child: Center(
        child: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : tokens.motionFast,
          switchInCurve: kAppSpringCurve,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) =>
              MediaQuery.disableAnimationsOf(context)
              ? child
              : FadeTransition(
                  opacity: animation,
                  child: effects.animateDecorativeScale
                      ? ScaleTransition(
                          scale: animation.drive(
                            Tween<double>(begin: 0.85, end: 1),
                          ),
                          child: child,
                        )
                      : child,
                ),
          child: iconWidget != null
              ? IconTheme.merge(
                  key: const ValueKey<String>('feedback_custom_icon'),
                  data: IconThemeData(size: 16, color: accent),
                  child: iconWidget!,
                )
              : Icon(
                  icon,
                  key: ValueKey<IconData>(icon),
                  size: AppDesignTokens.opticalIconSize(icon, 16),
                  color: accent,
                ),
        ),
      ),
    );
    final Widget leadingIcon = countdownFraction == null
        ? iconChip
        : RepaintBoundary(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(
                begin: countdownFraction,
                end: countdownFraction,
              ),
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: iconChip,
              builder: (context, fraction, child) => CustomPaint(
                foregroundPainter: _FeedbackCountdownRingPainter(
                  fraction: fraction,
                  color: accent,
                  cornerRadius: isClassic ? tokens.classicRadiusControl : null,
                ),
                child: child,
              ),
            ),
          );

    final isWindows = theme.platform == TargetPlatform.windows;
    final textContent = Column(
      key: ValueKey((message, title)),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null) ...[
          Text(
            title!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: cs.onSurface,
              fontWeight: isWindows ? FontWeight.w600 : FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.micro),
        ],
        Text(
          displayMessage,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style:
              (title != null
                      ? theme.textTheme.bodySmall
                      : theme.textTheme.labelLarge)
                  ?.copyWith(
                    color: title != null
                        ? cs.onSurfaceVariant
                        : cs.onSurface,
                    fontWeight: title != null
                        ? (isWindows ? FontWeight.w400 : FontWeight.w600)
                        : (isWindows ? FontWeight.w600 : FontWeight.w700),
                    height: 1.25,
                    fontFeatures: const [
                      FontFeature.tabularFigures(),
                    ],
                  ),
        ),
      ],
    );

    final surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(resolvedBorderRadius),
        border: Border.all(
          color: isClassic
              ? appClassicBarBorderColor(cs, tokens)
              : appOverlayBorderColor(cs, tokens, elevated: true),
        ),
      ),
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            leadingIcon,
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  vertical: math.max(
                    0.0,
                    _verticalPadding - padding.vertical / 2,
                  ),
                ),
                child: MediaQuery.disableAnimationsOf(context)
                    ? textContent
                    : AnimatedSize(
                        duration: isWindows
                            ? effects.feedbackEnterDuration
                            : tokens.motionFast,
                        curve: effects.overlayCurve,
                        alignment: Alignment.centerLeft,
                        child: AnimatedSwitcher(
                          duration: isWindows
                              ? effects.feedbackEnterDuration
                              : tokens.motionFast,
                          switchInCurve: effects.overlayCurve,
                          switchOutCurve: effects.overlayReverseCurve,
                          layoutBuilder: _feedbackContentLayout,
                          child: textContent,
                        ),
                      ),
              ),
            ),
            AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : isWindows
                  ? effects.feedbackEnterDuration
                  : kAppFadeDuration,
              switchInCurve: effects.overlayCurve,
              switchOutCurve: effects.overlayReverseCurve,
              layoutBuilder: _feedbackContentLayout,
              child: trailing == null
                  ? const SizedBox.shrink()
                  : Padding(
                      key: trailing!.key,
                      padding: const EdgeInsets.only(left: 8),
                      child: trailing!,
                    ),
            ),
          ],
        ),
      ),
    );

    final resolvedRadius = BorderRadius.circular(resolvedBorderRadius);
    final shadow = BoxDecoration(
      borderRadius: resolvedRadius,
      boxShadow: [
        BoxShadow(
          color: cs.shadow.withValues(alpha: isClassic ? 0.12 : 0.14),
          blurRadius: isClassic ? 14 : 18,
          spreadRadius: isClassic ? -3 : -5,
          offset: Offset(0, isClassic ? 6 : 8),
        ),
      ],
    );

    Widget buildGlass(double opacity, Widget foreground) => AppGlassSurface(
      enabled: tokens.barGlassEnabled,
      backgroundColor: surfaceColor.withValues(
        alpha: surfaceColor.a * opacity,
      ),
      borderRadius: resolvedRadius,
      blurProgress: opacity,
      child: foreground,
    );

    final animation = appearance;
    final Widget result;
    if (animation == null) {
      result = DecoratedBox(
        decoration: shadow,
        child: buildGlass(1, surface),
      );
    } else if (!tokens.barGlassEnabled) {
      result = FadeTransition(
        opacity: animation,
        child: DecoratedBox(
          decoration: shadow,
          child: buildGlass(1, surface),
        ),
      );
    } else {
      // Keep the animated shadow in its own cached layer so fade frames do not
      // re-rasterize the Gaussian blur shadow or isolate the glass backdrop.
      result = Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: FadeTransition(
              opacity: animation,
              child: RepaintBoundary(child: DecoratedBox(decoration: shadow)),
            ),
          ),
          AnimatedBuilder(
            animation: animation,
            child: FadeTransition(opacity: animation, child: surface),
            builder: (_, child) =>
                buildGlass(animation.value.clamp(0.0, 1.0), child!),
          ),
        ],
      );
    }
    return Semantics(liveRegion: true, child: result);
  }
}

Widget _feedbackContentLayout(
  Widget? currentChild,
  List<Widget> previousChildren,
) {
  return Stack(
    alignment: Alignment.centerLeft,
    children: [
      for (final child in previousChildren)
        IgnorePointer(
          child: ExcludeFocus(child: ExcludeSemantics(child: child)),
        ),
      ?currentChild,
    ],
  );
}

class _FeedbackCountdownRingPainter extends CustomPainter {
  const _FeedbackCountdownRingPainter({
    required this.fraction,
    required this.color,
    this.cornerRadius,
  });

  final double fraction;
  final Color color;
  final double? cornerRadius;

  @override
  void paint(Canvas canvas, Size size) {
    final clamped = fraction.clamp(0.0, 1.0);
    if (clamped <= 0) return;
    const strokeWidth = 1.6;
    final rect = (Offset.zero & size).deflate(strokeWidth / 2);
    final trackPaint = Paint()
      ..color = color.withValues(alpha: 0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..isAntiAlias = true;
    final arcPaint = Paint()
      ..color = color.withValues(alpha: 0.78)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    final radius = cornerRadius;
    if (radius != null) {
      final rrect = RRect.fromRectAndRadius(
        Offset.zero & size,
        Radius.circular(radius),
      ).deflate(strokeWidth / 2);
      canvas.drawRRect(rrect, trackPaint);
      final path = Path()..addRRect(rrect);
      for (final metric in path.computeMetrics()) {
        final extract = metric.extractPath(0, metric.length * clamped);
        canvas.drawPath(extract, arcPaint);
      }
      return;
    }
    final sweep = clamped * 2 * math.pi;
    canvas.drawOval(rect, trackPaint);
    canvas.drawArc(rect, -math.pi / 2, sweep, false, arcPaint);
  }

  @override
  bool shouldRepaint(covariant _FeedbackCountdownRingPainter oldDelegate) {
    return oldDelegate.fraction != fraction ||
        oldDelegate.color != color ||
        oldDelegate.cornerRadius != cornerRadius;
  }
}

Color _accentColor(BuildContext context, AppFeedbackTone tone) {
  final cs = Theme.of(context).colorScheme;
  final tokens = AppDesignTokens.of(context);
  return switch (tone) {
    AppFeedbackTone.info => cs.primary,
    AppFeedbackTone.success => tokens.success,
    AppFeedbackTone.warning => tokens.warning,
    AppFeedbackTone.destructive => cs.error,
  };
}

IconData _defaultIconForTone(AppFeedbackTone tone) => switch (tone) {
  AppFeedbackTone.info => Icons.info_outline_rounded,
  AppFeedbackTone.success => Icons.check_circle_outline_rounded,
  AppFeedbackTone.warning => Icons.warning_amber_rounded,
  AppFeedbackTone.destructive => Icons.delete_outline_rounded,
};

extension UiOperationServiceFeedback on UiOperationService {
  Future<T?> runWithFeedback<T>({
    required BuildContext context,
    required UiOperationScope scope,
    required String labelKey,
    required UiOperationTask<T> task,
    required String failureMessage,
    required String operationFailedTitle,
    String? retryLabel,
    bool cancelPrevious = true,
    VoidCallback? onRetry,
  }) async {
    try {
      return await run<T>(
        scope: scope,
        labelKey: labelKey,
        task: task,
        cancelPrevious: cancelPrevious,
      );
    } catch (error, stackTrace) {
      AppLogService.error(
        'operation_failed: $scope',
        error: error,
        stackTrace: stackTrace,
      );
      if (context.mounted) {
        showAppSnackBar(
          context,
          failureMessage,
          tone: AppFeedbackTone.destructive,
          title: operationFailedTitle,
          icon: Icons.error_outline_rounded,
          actionLabel: onRetry != null ? retryLabel : null,
          onAction: onRetry,
          duration: onRetry != null ? const Duration(seconds: 6) : null,
        );
      }
      return null;
    }
  }
}

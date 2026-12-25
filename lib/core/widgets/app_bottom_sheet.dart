import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_buttons.dart';
import 'app_dialog.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'windows_smooth_scroll_controller.dart';

class AppBottomSheet {
  static const headerSpacing = 8.0;
  static const _bottomInset = 16.0;
  static const horizontalPadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.lg,
  );
  static const headerPadding = EdgeInsets.fromLTRB(
    AppSpacing.lg,
    0,
    AppSpacing.lg,
    headerSpacing,
  );
  static const bottomPadding = EdgeInsets.only(bottom: _bottomInset);
  static const contentPadding = EdgeInsets.fromLTRB(
    AppSpacing.lg,
    0,
    AppSpacing.lg,
    _bottomInset,
  );
  static const dialogTopPadding = AppSpacing.lg;
  static const dialogSurfaceKey = ValueKey<String>(
    'app_bottom_sheet_dialog_surface',
  );
  // Matches showAppDialog's default outerPadding (EdgeInsets.all(AppSpacing.xl)).
  static const _windowsDialogHorizontalPadding = AppSpacing.xl * 2;

  /// Shows a bottom sheet on mobile and a centered dialog on Windows.
  static Duration reverseAnimationDurationOf(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return Duration.zero;
    final effects = AppInteractionEffects.of(context);
    return Theme.of(context).platform == TargetPlatform.windows
        ? effects.overlayExitDuration
        : effects.sheetExitDuration;
  }

  static Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool isScrollControlled = true,
    bool useRootNavigator = true,
    bool showDragHandle = true,
    bool enableDrag = true,
    bool isDismissible = true,
    Color? backgroundColor,
    double? elevation,
    ShapeBorder? shape,
    Clip? clipBehavior,
    AnimationStyle? sheetAnimationStyle,
  }) {
    final theme = Theme.of(context);
    if (theme.platform == TargetPlatform.windows) {
      return showAppDialog<T>(
        context: context,
        barrierDismissible: isDismissible,
        useRootNavigator: useRootNavigator,
        maxWidth: double.infinity,
        builder: (_) => _AppBottomSheetDialogSurface(
          key: dialogSurfaceKey,
          isScrollControlled: isScrollControlled,
          showTopPadding: showDragHandle,
          backgroundColor: backgroundColor,
          shape: shape,
          clipBehavior: clipBehavior,
          builder: builder,
        ),
      );
    }

    final effectiveAnimationStyle = MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : sheetAnimationStyle ??
              AnimationStyle(
                duration: AppInteractionEffects.of(context).sheetEnterDuration,
                reverseDuration: reverseAnimationDurationOf(context),
                curve: AppInteractionEffects.of(context).overlayCurve,
                reverseCurve: AppInteractionEffects.of(
                  context,
                ).overlayReverseCurve,
              );

    final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
    final localizations = MaterialLocalizations.of(context);
    final tokens = AppDesignTokens.of(context);
    final sheetTheme = theme.bottomSheetTheme;
    return navigator.push<T>(
      _AppBottomSheetRoute<T>(
        capturedThemes: InheritedTheme.capture(
          from: context,
          to: navigator.context,
        ),
        barrierLabel: localizations.scrimLabel,
        barrierOnTapHint: localizations.scrimOnTapHint(
          localizations.bottomSheetLabel,
        ),
        modalBarrierColor:
            sheetTheme.modalBarrierColor ??
            kSecondaryOverlayConfig.scrimColor(context, 1.0),
        isScrollControlled: isScrollControlled,
        showDragHandle: showDragHandle,
        enableDrag: enableDrag,
        isDismissible: isDismissible,
        sheetAnimationStyle: effectiveAnimationStyle,
        backgroundColor: backgroundColor,
        elevation: elevation ?? sheetTheme.modalElevation ?? 8,
        shape:
            shape ??
            sheetTheme.shape ??
            RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(tokens.radiusOverlay),
              ),
              side: BorderSide(
                color: appOverlayBorderColor(
                  theme.colorScheme,
                  tokens,
                  elevated: true,
                ),
              ),
            ),
        clipBehavior: clipBehavior,
        constraints: const BoxConstraints(minWidth: double.infinity),
        builder: (ctx) => ScrollConfiguration(
          behavior: ScrollConfiguration.of(ctx).copyWith(scrollbars: false),
          child: RepaintBoundary(
            child: SafeArea(top: false, child: Builder(builder: builder)),
          ).withWindowsSmoothScroll(),
        ),
      ),
    );
  }
}

class _AppBottomSheetDialogSurface extends StatelessWidget {
  const _AppBottomSheetDialogSurface({
    super.key,
    required this.isScrollControlled,
    required this.showTopPadding,
    required this.backgroundColor,
    required this.shape,
    required this.clipBehavior,
    required this.builder,
  });

  final bool isScrollControlled;
  final bool showTopPadding;
  final Color? backgroundColor;
  final ShapeBorder? shape;
  final Clip? clipBehavior;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final sheetTheme = theme.bottomSheetTheme;
    final borderRadius = BorderRadius.circular(tokens.radiusOverlay);
    final maxAvailableWidth = math.max(
      0.0,
      size.width - AppBottomSheet._windowsDialogHorizontalPadding,
    );
    final targetWidth = (size.width * 0.5)
        .clamp(
          math.min(420.0, maxAvailableWidth),
          math.min(600.0, maxAvailableWidth),
        )
        .toDouble();
    final maxHeight = isScrollControlled
        ? size.height * 0.75
        : size.height * (9.0 / 16.0);
    final resolvedShape =
        shape ??
        RoundedRectangleBorder(
          borderRadius: borderRadius,
          side: BorderSide(
            color: appOverlayBorderColor(cs, tokens, elevated: true),
          ),
        );
    final shadowRadius = shape is RoundedRectangleBorder
        ? (shape! as RoundedRectangleBorder).borderRadius
        : borderRadius;
    final resolvedBackground =
        backgroundColor ??
        sheetTheme.modalBackgroundColor ??
        sheetTheme.backgroundColor ??
        appFloatingSurfaceColor(cs);

    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: targetWidth,
          maxWidth: targetWidth,
          maxHeight: maxHeight,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: shadowRadius,
            boxShadow: appOverlayBoxShadows(cs),
          ),
          child: Material(
            color: resolvedBackground,
            surfaceTintColor: Colors.transparent,
            shape: resolvedShape,
            clipBehavior: clipBehavior ?? Clip.antiAlias,
            child: RepaintBoundary(
              child: Padding(
                padding: EdgeInsets.only(
                  top: showTopPadding ? AppBottomSheet.dialogTopPadding : 0,
                ),
                child: Builder(builder: builder),
              ),
            ).withWindowsSmoothScroll(),
          ),
        ),
      ),
    );
  }
}

class AppBottomSheetHeader extends StatelessWidget {
  const AppBottomSheetHeader({
    super.key,
    required this.icon,
    required this.title,
    this.trailing,
    this.iconKey,
  });

  final IconData icon;
  final String title;
  final Widget? trailing;
  final Key? iconKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(tokens.radiusSmall),
            ),
            child: Icon(
              icon,
              key: iconKey,
              size: AppDesignTokens.opticalIconSize(icon, 22),
              color: cs.primary,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
              ),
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

class AppBottomSheetActions extends StatelessWidget {
  const AppBottomSheetActions({
    super.key,
    this.cancelKey,
    this.confirmKey,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.onCancel,
    required this.onConfirm,
  });

  final Key? cancelKey;
  final Key? confirmKey;
  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback? onCancel;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) {
    return AppDialogActions(
      children: [
        AppSecondaryButton(
          key: cancelKey,
          onPressed: onCancel,
          label: cancelLabel,
        ),
        AppPrimaryButton(
          key: confirmKey,
          onPressed: onConfirm,
          label: confirmLabel,
        ),
      ],
    );
  }
}

class _AppBottomSheetRoute<T> extends ModalBottomSheetRoute<T> {
  _AppBottomSheetRoute({
    required super.builder,
    required super.isScrollControlled,
    super.capturedThemes,
    super.barrierLabel,
    super.barrierOnTapHint,
    super.modalBarrierColor,
    super.showDragHandle,
    super.enableDrag,
    super.isDismissible,
    super.sheetAnimationStyle,
    super.backgroundColor,
    super.elevation,
    super.shape,
    super.clipBehavior,
    super.constraints,
  });

  final ValueNotifier<double> _visibleOpacity = ValueNotifier<double>(0);
  late final Animation<double> _visibleOpacityAnimation =
      Animation<double>.fromValueListenable(_visibleOpacity);
  Animation<double>? _trackedAnimation;
  double _lastAnimationValue = 0;
  VelocityTracker? _pointerVelocityTracker;
  int? _trackedPointer;
  double _releaseDownwardVelocity = 0;
  double _lastSheetViewportHeight = 600;

  @override
  Curve get barrierCurve => kAppFadeCurve;

  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    if (offstage) return barrier;

    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: AppModalBackground(
            animation: animation!,
            showScrim: false,
            curve: barrierCurve,
            reverseCurve: barrierCurve,
            blurReverseCurve: barrierCurve,
          ),
        ),
        barrier,
      ],
    );
  }

  @override
  Simulation? createSimulation({required bool forward}) {
    final now = DateTime.now();
    final recentDragRelease =
        _lastPointerUpAt != null &&
        now.difference(_lastPointerUpAt!) < const Duration(milliseconds: 120);
    if (!forward &&
        controller != null &&
        controller!.value > 0 &&
        controller!.value < 1.0 &&
        recentDragRelease &&
        _releaseDownwardVelocity > 420 &&
        _lastSheetViewportHeight > 0) {
      final velocityPx = _releaseDownwardVelocity;
      _releaseDownwardVelocity = 0;
      _lastPointerUpAt = null;
      final velocityFraction = (velocityPx / (_lastSheetViewportHeight * 0.6))
          .clamp(0.8, 8.0);
      return SpringSimulation(
        SpringDescription.withDampingRatio(mass: 1.0, stiffness: 520.0),
        controller!.value,
        0.0,
        -velocityFraction,
        tolerance: const Tolerance(velocity: 0.01),
      );
    }
    _releaseDownwardVelocity = 0;
    _lastPointerUpAt = null;
    return super.createSimulation(forward: forward);
  }

  DateTime? _lastPointerUpAt;

  void _attachAnimation(Animation<double> animation) {
    if (identical(_trackedAnimation, animation)) return;
    _trackedAnimation?.removeListener(_syncOpeningOpacity);
    _trackedAnimation?.removeStatusListener(_handleAnimationStatus);
    _trackedAnimation = animation;
    _lastAnimationValue = animation.value;
    _syncOpeningOpacity();
    animation.addListener(_syncOpeningOpacity);
    animation.addStatusListener(_handleAnimationStatus);
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _visibleOpacity.value = 1.0;
    } else if (status == AnimationStatus.dismissed) {
      // Clear any partial entrance opacity so RenderAnimatedOpacity drops its
      // offscreen OpacityLayer on dismissal.
      _visibleOpacity.value = 0.0;
    }
  }

  void _syncOpeningOpacity() {
    final animation = _trackedAnimation;
    if (animation == null) return;
    final value = animation.value;
    final status = animation.status;
    final draggedDownDuringEntrance =
        value < _lastAnimationValue &&
        status != AnimationStatus.reverse &&
        _visibleOpacity.value > 0 &&
        _visibleOpacity.value < 1;
    _lastAnimationValue = value;
    if (status == AnimationStatus.completed || draggedDownDuringEntrance) {
      _visibleOpacity.value = 1.0;
      return;
    }
    if (status == AnimationStatus.dismissed) {
      _visibleOpacity.value = 0.0;
      return;
    }
    // Keep the opening fade, and hold its reached opacity when a programmatic
    // close interrupts the entrance.
    final openingOpacity = kAppSpringCurve.transform(value);
    if (openingOpacity >= 1 - 1e-4) {
      _visibleOpacity.value = 1.0;
    } else if (openingOpacity > _visibleOpacity.value) {
      _visibleOpacity.value = openingOpacity;
    }
  }

  @override
  void dispose() {
    _trackedAnimation?.removeListener(_syncOpeningOpacity);
    _trackedAnimation?.removeStatusListener(_handleAnimationStatus);
    _trackedAnimation = null;
    _visibleOpacity.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final size = MediaQuery.sizeOf(context);
    _lastSheetViewportHeight = size.height;
    final constrainWidth = size.width > size.height;
    final rawPage = super.buildPage(context, animation, secondaryAnimation);
    final page = isScrollControlled
        ? ConstrainedBox(
            constraints: BoxConstraints(maxHeight: size.height * 0.75),
            child: rawPage,
          )
        : rawPage;
    final targetWidth = constrainWidth
        ? (size.width * 0.5)
              .clamp(math.min(420.0, size.width), math.min(600.0, size.width))
              .toDouble()
        : size.width;
    final constrainedPage = Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        width: targetWidth,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: enableDrag
              ? (event) {
                  _trackedPointer = event.pointer;
                  _releaseDownwardVelocity = 0;
                  _pointerVelocityTracker = VelocityTracker.withKind(event.kind)
                    ..addPosition(event.timeStamp, event.position);
                }
              : null,
          onPointerMove: enableDrag
              ? (event) {
                  if (event.pointer == _trackedPointer) {
                    _pointerVelocityTracker?.addPosition(
                      event.timeStamp,
                      event.position,
                    );
                  }
                }
              : null,
          onPointerUp: enableDrag
              ? (event) {
                  if (event.pointer == _trackedPointer) {
                    _releaseDownwardVelocity =
                        _pointerVelocityTracker
                            ?.getVelocity()
                            .pixelsPerSecond
                            .dy ??
                        0;
                    _lastPointerUpAt = DateTime.now();
                    _trackedPointer = null;
                    _pointerVelocityTracker = null;
                  }
                }
              : null,
          onPointerCancel: enableDrag
              ? (event) {
                  if (event.pointer == _trackedPointer) {
                    _releaseDownwardVelocity = 0;
                    _lastPointerUpAt = null;
                    _trackedPointer = null;
                    _pointerVelocityTracker = null;
                  }
                }
              : null,
          child: page,
        ),
      ),
    );
    _attachAnimation(animation);
    return AppFadeTransition(
      opacity: _visibleOpacityAnimation,
      child: constrainedPage,
    );
  }
}

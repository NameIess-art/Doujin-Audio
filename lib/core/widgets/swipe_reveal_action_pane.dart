import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../ui/color_contrast.dart';
import 'app_buttons.dart';

import 'app_feedback.dart';
import 'app_transitions.dart';

@immutable
class SwipeRevealAction {
  const SwipeRevealAction({
    required this.icon,
    required this.onPressed,
    this.iconWidget,
    this.tooltip,
    this.primary = false,
    this.destructive = false,
    this.feedback = AppInteractionFeedbackType.selection,
  });

  final IconData icon;
  final Widget? iconWidget;
  final String? tooltip;
  final VoidCallback onPressed;
  final bool primary;
  final bool destructive;
  final AppInteractionFeedbackType feedback;
}

/// Draws the revealed actions; gesture and close state belong to the card.
class SwipeRevealActionPane extends StatelessWidget {
  const SwipeRevealActionPane({
    super.key,
    required this.actions,
    required this.fromStart,
    required this.vertical,
    required this.width,
    required this.progress,
    required this.shape,
    required this.label,
    required this.tooltip,
    required this.onAction,
    this.color,
    this.dragging = false,
    this.progressAnimation,
  });

  final List<SwipeRevealAction> actions;
  final bool fromStart;
  final bool vertical;
  final double width;
  final double progress;
  final ShapeBorder shape;
  final String label;
  final String tooltip;
  final Color? color;
  final bool dragging;
  final Animation<double>? progressAnimation;
  final ValueChanged<VoidCallback> onAction;

  static double _scaleForProgress(double value) {
    if (value <= 0) return 0.82;
    if (value <= 1.0) {
      return 0.82 + 0.18 * Curves.easeOutCubic.transform(value);
    }
    return (1.0 + (value - 1.0) * 0.14).clamp(1.0, 1.05);
  }

  static double _opacityForProgress(double value) {
    return Curves.easeOut.transform((value / 0.42).clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final disableAnimations =
        dragging || MediaQuery.disableAnimationsOf(context);
    final destructive = actions.any((action) => action.destructive);
    final useDarkErrorContainer =
        color == null &&
        destructive &&
        Theme.of(context).brightness == Brightness.dark;
    final baseColor =
        color ??
        (destructive
            ? useDarkErrorContainer
                  ? cs.errorContainer
                  : cs.error
            : cs.primary);
    final onColor = useDarkErrorContainer
        ? cs.onErrorContainer
        : appReadableOnColor(baseColor);
    final revealShape = switch (shape) {
      final OutlinedBorder shape => shape.copyWith(side: BorderSide.none),
      final ShapeBorder shape => shape,
    };
    final showVertical = vertical && actions.length > 1;
    final liveAnimation = progressAnimation;

    Widget button(SwipeRevealAction action, double size) {
      final background = action.primary
          ? action.destructive
                ? onColor
                : onColor.withValues(alpha: 0.3)
          : onColor.withValues(alpha: 0.18);
      return SwipeRevealActionButton(
        onPressed: () {
          AppInteractionFeedback.trigger(action.feedback);
          onAction(action.onPressed);
        },
        backgroundColor: background,
        foregroundColor: action.destructive ? baseColor : onColor,
        tooltip: action.tooltip,
        icon: action.icon,
        iconWidget: action.iconWidget,
        tonal: !action.destructive,
        size: size,
      );
    }

    final hintContent = LayoutBuilder(
      builder: (context, constraints) {
        final tokens = AppDesignTokens.of(context);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: AppSpacing.xxs,
              ),
              decoration: BoxDecoration(
                color: onColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(tokens.radiusCapsule),
                border: Border.all(color: onColor.withValues(alpha: 0.18)),
              ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.swipe_left_rounded, size: 14, color: onColor),
                const SizedBox(width: AppSpacing.xxs),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: onColor,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (constraints.maxHeight >= 64) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              tooltip,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: onColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      );
      },
    );

    final buttonsContent = LayoutBuilder(
      builder: (context, constraints) {
        const gap = 4.0;
        final maxHeight = constraints.maxHeight;
        final minVerticalHeight =
            actions.length * 38.0 + gap * (actions.length - 1);
        // Short cards (< 96dp tall -> inner maxHeight < 80dp) or stacks whose
        // 38dp buttons exceed available height switch to a horizontal row so
        // the Column never overflows vertically.
        final useVertical =
            showVertical &&
            (!maxHeight.isFinite ||
                (maxHeight >= 80.0 && maxHeight >= minVerticalHeight));
        if (useVertical) {
          final available = maxHeight.isFinite
              ? (maxHeight - gap * (actions.length - 1)) / actions.length
              : 48.0;
          final size = available.clamp(38.0, 48.0);
          return SizedBox(
            width: math.max(size, width - 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var index = 0; index < actions.length; index++) ...[
                  if (index > 0) const SizedBox(height: gap),
                  button(actions[index], size),
                ],
              ],
            ),
          );
        }
        final horizontalGap = showVertical ? 6.0 : 8.0;
        final verticalMargin = showVertical ? 4.0 : 12.0;
        final rawHeight = maxHeight.isFinite
            ? math.max(0.0, maxHeight - verticalMargin)
            : 54.0;
        final minButtonSize = showVertical ? 28.0 : 40.0;
        final maxButtonSize = showVertical ? 44.0 : 54.0;
        final heightBound = rawHeight >= minButtonSize
            ? rawHeight.clamp(minButtonSize, maxButtonSize)
            : rawHeight;
        final maxWidth = constraints.maxWidth;
        final size = maxWidth.isFinite && actions.isNotEmpty
            ? math.min(
                heightBound,
                math.max(
                  0.0,
                  (maxWidth - horizontalGap * (actions.length - 1)) /
                      actions.length,
                ),
              )
            : heightBound;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var index = 0; index < actions.length; index++) ...[
              if (index > 0) SizedBox(width: horizontalGap),
              button(actions[index], size),
            ],
          ],
        );
      },
    );

    return DecoratedBox(
      decoration: ShapeDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(baseColor, onColor, 0.08)!, baseColor],
        ),
        shape: revealShape,
      ),
      child: Stack(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(
                left: 18,
                right: showVertical
                    ? width + 26
                    : actions.length > 2
                    ? 216
                    : actions.length > 1
                    ? 158
                    : 86,
              ),
              child: fromStart
                  ? const SizedBox.shrink()
                  : liveAnimation != null
                  ? FadeTransition(
                      opacity: _ClampedCurveAnimation(
                        parent: liveAnimation,
                        curve: Curves.easeOutCubic,
                      ),
                      child: hintContent,
                    )
                  : progress == 0
                  ? const SizedBox.shrink()
                  : AnimatedOpacity(
                      opacity: 0.24 + progress * 0.76,
                      duration: disableAnimations
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      child: hintContent,
                    ),
            ),
          ),
          Align(
            alignment: fromStart ? Alignment.centerLeft : Alignment.centerRight,
            child: Padding(
              padding: EdgeInsets.only(
                top: 8,
                bottom: 8,
                left: fromStart ? 10 : 0,
                right: fromStart ? 0 : 10,
              ),
              child: liveAnimation != null
                  ? FadeTransition(
                      opacity: liveAnimation.drive(
                        const _FuncTween(_opacityForProgress),
                      ),
                      child: ScaleTransition(
                        scale: liveAnimation.drive(
                          const _FuncTween(_scaleForProgress),
                        ),
                        child: buttonsContent,
                      ),
                    )
                  : Opacity(
                      opacity: _opacityForProgress(progress),
                      child: AnimatedScale(
                        scale: _scaleForProgress(progress),
                        duration: disableAnimations
                            ? Duration.zero
                            : (progress >= 0.58
                                  ? kAppMotionStandard
                                  : kAppMotionFast),
                        curve: progress >= 0.58
                            ? kAppSpringBackCurve
                            : Curves.easeOutCubic,
                        child: buttonsContent,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ClampedCurveAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ClampedCurveAnimation({required this.parent, required this.curve});

  @override
  final Animation<double> parent;
  final Curve curve;

  @override
  double get value => curve.transform(parent.value.clamp(0.0, 1.0));
}

class SwipeRevealActionButton extends StatelessWidget {
  const SwipeRevealActionButton({
    super.key,
    required this.onPressed,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.tooltip,
    required this.icon,
    this.iconWidget,
    this.tonal = false,
    this.size = 54,
  });

  final VoidCallback onPressed;
  final Color backgroundColor;
  final Color foregroundColor;
  final String? tooltip;
  final IconData icon;
  final Widget? iconWidget;
  final bool tonal;
  final double size;

  @override
  Widget build(BuildContext context) {
    final iconSize = math.min(size, (size * 0.48).clamp(16.0, 26.0));
    final style = appCompactIconButtonStyle(
      size: size,
      iconSize: iconSize,
      backgroundColor: backgroundColor,
      foregroundColor: foregroundColor,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      allowThemeHighlight: false,
    ).copyWith(animationDuration: kAppSelectionDuration);
    final effectiveIcon = iconWidget != null
        ? IconTheme.merge(
            data: IconThemeData(size: iconSize, color: foregroundColor),
            child: iconWidget!,
          )
        : Icon(icon, size: iconSize);
    return tonal
        ? IconButton.filledTonal(
            onPressed: onPressed,
            style: style,
            tooltip: tooltip,
            icon: effectiveIcon,
          )
        : IconButton.filled(
            onPressed: onPressed,
            style: style,
            tooltip: tooltip,
            icon: effectiveIcon,
          );
  }
}

class _FuncTween extends Animatable<double> {
  const _FuncTween(this._transform);

  final double Function(double) _transform;

  @override
  double transform(double t) => _transform(t);
}

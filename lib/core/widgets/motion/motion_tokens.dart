part of '../app_transitions.dart';

const kAppFadeDuration = Duration(milliseconds: 320);
const kAppFadeCurve = Curves.easeInOutCubic;
const kPlaceholderContentTransitionDuration = Duration(milliseconds: 220);
const kAppMotionStandard = AppDesignTokens.defaultMotionStandard;
const kAppMotionSlow = AppDesignTokens.defaultMotionSlow;
const kAppSelectionDuration = Duration(milliseconds: 120);
const kAppPagePushDuration = Duration(milliseconds: 320);
const kAppPagePopDuration = Duration(milliseconds: 260);
const kAppOverlayDuration = Duration(milliseconds: 260);

/// Fast-attack spring deceleration curve without overshoot for menus and overlays.
const Curve kAppSpringCurve = Cubic(0.18, 0.9, 0.25, 1.0);

/// Emphasized fast-out curve for crisp page and panel deceleration.
const Curve kAppFastOutCurve = Cubic(0.2, 0.0, 0.0, 1.0);

/// Subtle spring release curve with slight overshoot for tactile micro-interactions.
const Curve kAppSpringBackCurve = Curves.easeOutBack;

class SecondaryOverlayConfig {
  const SecondaryOverlayConfig({
    this.backgroundOpacity = 0.52,
    this.transitionDuration = kAppOverlayDuration,
    this.reverseTransitionDuration = kAppOverlayDuration,
    this.curve = kAppSpringCurve,
    this.reverseCurve = Curves.easeInCubic,
  });

  final double backgroundOpacity;
  final Duration transitionDuration;
  final Duration reverseTransitionDuration;
  final Curve curve;
  final Curve reverseCurve;

  Color scrimColor(BuildContext context, double progress) {
    return Theme.of(context).colorScheme.scrim.withValues(
      alpha: backgroundOpacity * progress.clamp(0.0, 1.0),
    );
  }
}

const kSecondaryOverlayConfig = SecondaryOverlayConfig();

AnimationStyle appExpansionAnimationStyle(BuildContext context) {
  if (MediaQuery.disableAnimationsOf(context)) {
    return AnimationStyle.noAnimation;
  }
  return const AnimationStyle(
    duration: kAppMotionStandard,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
}

part of 'interaction_effects.dart';

/// Preserve the established touch motion independently of desktop tuning.
class _AndroidInteractionEffects extends AppInteractionEffects {
  const _AndroidInteractionEffects();

  @override
  bool get animateDecorativeScale => true;
  @override
  bool get animateThemeReveal => true;
  @override
  Duration get menuEnterDuration => const Duration(milliseconds: 200);
  @override
  Duration get menuExitDuration => const Duration(milliseconds: 200);
  @override
  Duration get menuSwitchEnterDuration => const Duration(milliseconds: 220);
  @override
  Duration get menuSwitchExitDuration => const Duration(milliseconds: 180);
  @override
  Duration get overlayEnterDuration => const Duration(milliseconds: 260);
  @override
  Duration get overlayExitDuration => const Duration(milliseconds: 260);
  @override
  Duration get sheetEnterDuration => const Duration(milliseconds: 280);
  @override
  Duration get sheetExitDuration => kAppMotionFast;
  @override
  Duration get feedbackEnterDuration => const Duration(milliseconds: 280);
  @override
  Duration get feedbackExitDuration => const Duration(milliseconds: 280);
  @override
  Duration get pagePushDuration => const Duration(milliseconds: 320);
  @override
  Duration get pagePopDuration => const Duration(milliseconds: 260);
  @override
  Duration get tabSwitchDuration => const Duration(milliseconds: 280);
  @override
  Duration get sessionDetailPushDuration => const Duration(milliseconds: 380);
  @override
  Duration get sessionDetailPopDuration => const Duration(milliseconds: 320);
  @override
  Duration get navigationCollapseDuration => const Duration(milliseconds: 360);
  @override
  Duration get navigationExpandDuration => kThemeAnimationDuration;
  @override
  Curve get overlayCurve => const Cubic(0.18, 0.9, 0.25, 1.0);
  @override
  Curve get overlayReverseCurve => Curves.easeInCubic;
  @override
  Curve get menuReverseCurve =>
      const Interval(0.20, 1.0, curve: Curves.easeInCubic);
  @override
  Curve get menuBackdropCurve => overlayCurve;
  @override
  Curve get menuBackdropReverseCurve => Curves.easeInQuad;
  @override
  Curve get dropdownReverseCurve =>
      const Interval(0.20, 1.0, curve: Curves.easeInQuad);
  @override
  Curve get iconTintCurve => Curves.easeOutQuad;
  @override
  Curve get cardFeedbackCurve => Curves.easeOutCubic;
  @override
  double get menuBeginScale => 0.88;
  @override
  double get selectionMenuBeginScale => 0.92;
  @override
  Curve menuScaleCurve({required bool pointerAnchored}) =>
      pointerAnchored ? overlayCurve : const Cubic(0.2, 0.92, 0.25, 1.032);
  @override
  double iconPressScale({required bool transport}) => transport ? 0.92 : 0.90;
  @override
  double? textPressScale({required bool scaleOnPress}) =>
      scaleOnPress ? 0.94 : null;
  @override
  double get surfacePressScale => 0.98;
  @override
  Widget buildScaleTransition({
    required Animation<double> scale,
    Alignment alignment = Alignment.center,
    required Widget child,
  }) => ScaleTransition(scale: scale, alignment: alignment, child: child);
  @override
  Duration buttonDuration(
    AppButtonFeedbackKind kind, {
    required bool pressed,
    bool transport = false,
  }) => switch (kind) {
    AppButtonFeedbackKind.icon => Duration(
      milliseconds: pressed ? (transport ? 70 : 60) : 165,
    ),
    AppButtonFeedbackKind.text => Duration(milliseconds: pressed ? 60 : 160),
    AppButtonFeedbackKind.surface => Duration(milliseconds: pressed ? 65 : 180),
  };

  @override
  Widget buildControlPanelTransition(
    Widget child, {
    required bool disableAnimations,
  }) => AnimatedSwitcher(
    duration: disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 360),
    switchInCurve: Curves.easeInOutCubic,
    switchOutCurve: Curves.easeInOutCubic,
    child: child,
  );

  @override
  Widget buildPlaybackIconTransition(Widget child, double beginScale) =>
      AnimatedSwitcher(
        duration: kAppPlaybackIconDuration,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(
              begin: beginScale,
              end: 1,
            ).chain(CurveTween(curve: Curves.easeOutBack)).animate(animation),
            child: AnimatedBuilder(
              animation: animation,
              child: child,
              builder: (context, innerChild) {
                final value = animation.value;
                if (value >= 0.999) return innerChild!;
                final progress = overlayCurve.transform(value.clamp(0.0, 1.0));
                final angle =
                    (animation.status == AnimationStatus.reverse
                        ? 0.22
                        : -0.22) *
                    (1.0 - progress);
                return Transform.rotate(
                  angle: angle,
                  transformHitTests: false,
                  child: innerChild,
                );
              },
            ),
          ),
        ),
        child: child,
      );
}

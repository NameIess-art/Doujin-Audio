part of 'interaction_effects.dart';

/// Desktop glyphs stay at their resting size throughout pointer and overlay
/// feedback, avoiding fractional scale changes in text and icon rasterization.
class _WindowsInteractionEffects extends AppInteractionEffects {
  const _WindowsInteractionEffects();

  @override
  bool get animateDecorativeScale => false;
  @override
  Duration get menuEnterDuration => const Duration(milliseconds: 160);
  @override
  Duration get menuExitDuration => const Duration(milliseconds: 120);
  @override
  Duration get overlayEnterDuration => const Duration(milliseconds: 160);
  @override
  Duration get overlayExitDuration => const Duration(milliseconds: 120);
  @override
  Duration get sheetEnterDuration => overlayEnterDuration;
  @override
  Duration get sheetExitDuration => overlayExitDuration;
  @override
  Duration get feedbackEnterDuration => overlayEnterDuration;
  @override
  Duration get feedbackExitDuration => overlayExitDuration;
  @override
  Duration get pagePushDuration => const Duration(milliseconds: 240);
  @override
  Duration get pagePopDuration => const Duration(milliseconds: 200);
  @override
  Duration get tabSwitchDuration => const Duration(milliseconds: 200);
  @override
  Duration get sessionDetailPushDuration => pagePushDuration;
  @override
  Duration get sessionDetailPopDuration => pagePopDuration;
  @override
  Duration get navigationCollapseDuration => tabSwitchDuration;
  @override
  Duration get navigationExpandDuration => tabSwitchDuration;
  @override
  Curve get overlayCurve => Curves.easeOutCubic;
  @override
  Curve get overlayReverseCurve => Curves.easeInCubic;
  @override
  Curve get menuReverseCurve => overlayReverseCurve;
  @override
  Curve get menuBackdropCurve => Curves.easeInOut;
  @override
  Curve get menuBackdropReverseCurve => Curves.easeInOut;
  // Material fades a dropdown during the first quarter of its pop animation.
  @override
  Curve get dropdownReverseCurve =>
      const Interval(0.75, 1.0, curve: Curves.easeInOut);
  @override
  Curve get iconTintCurve => Curves.easeInOut;
  @override
  Curve get cardFeedbackCurve => Curves.easeInOut;
  @override
  double get menuBeginScale => 1;
  @override
  double get selectionMenuBeginScale => 1;
  @override
  Curve menuScaleCurve({required bool pointerAnchored}) => overlayCurve;
  @override
  double iconPressScale({required bool transport}) => 1;
  @override
  double? textPressScale({required bool scaleOnPress}) => null;
  @override
  double get surfacePressScale => 1;
  @override
  Widget buildScaleTransition({
    required Animation<double> scale,
    Alignment alignment = Alignment.center,
    required Widget child,
  }) => child;
  @override
  Duration buttonDuration(
    AppButtonFeedbackKind kind, {
    required bool pressed,
    bool transport = false,
  }) => Duration(milliseconds: pressed ? 85 : 130);

  @override
  Widget buildControlPanelTransition(
    Widget child, {
    required bool disableAnimations,
  }) {
    final duration = overlayExitDuration + overlayEnterDuration;
    // Different glyphs share button slots. Finish drawing the old controls
    // before revealing the new ones instead of blending their outlines.
    return AnimatedSwitcher(
      duration: disableAnimations ? Duration.zero : duration,
      switchInCurve: Interval(
        overlayExitDuration.inMicroseconds / duration.inMicroseconds,
        1,
        curve: overlayCurve,
      ),
      switchOutCurve: Interval(
        overlayEnterDuration.inMicroseconds / duration.inMicroseconds,
        1,
        curve: overlayReverseCurve,
      ),
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.center,
        children: [
          for (final previous in previousChildren)
            IgnorePointer(
              child: ExcludeFocus(child: ExcludeSemantics(child: previous)),
            ),
          ?currentChild,
        ],
      ),
      transitionBuilder: (child, animation) => AnimatedBuilder(
        animation: animation,
        child: FadeTransition(opacity: animation, child: child),
        builder: (context, content) {
          final interactive =
              animation.status != AnimationStatus.reverse &&
              animation.value > 0;
          return IgnorePointer(
            ignoring: !interactive,
            child: ExcludeFocus(
              excluding: !interactive,
              child: ExcludeSemantics(excluding: !interactive, child: content!),
            ),
          );
        },
      ),
      child: child,
    );
  }

  @override
  Widget buildPlaybackIconTransition(Widget child, double beginScale) =>
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 160),
        reverseDuration: const Duration(milliseconds: 120),
        switchInCurve: Curves.easeInOutCubic,
        switchOutCurve: Curves.easeInOutCubic,
        child: child,
      );
}

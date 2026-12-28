part of 'interaction_effects.dart';

/// Desktop glyphs stay at their resting size throughout pointer and overlay
/// feedback, avoiding fractional scale changes in text and icon rasterization.
class _WindowsInteractionEffects extends AppInteractionEffects {
  const _WindowsInteractionEffects();

  @override
  bool get animateDecorativeScale => false;
  // The offscreen snapshot can rasterize glyphs at different pixel positions
  // from the live Skia window. Keep the live frame during appearance changes.
  @override
  bool get animateThemeReveal => false;
  @override
  Duration get menuEnterDuration => const Duration(milliseconds: 140);
  @override
  Duration get menuExitDuration => const Duration(milliseconds: 100);
  @override
  Duration get menuSwitchEnterDuration => const Duration(milliseconds: 150);
  @override
  Duration get menuSwitchExitDuration => const Duration(milliseconds: 110);
  @override
  Duration get overlayEnterDuration => const Duration(milliseconds: 150);
  @override
  Duration get overlayExitDuration => const Duration(milliseconds: 110);
  @override
  Duration get sheetEnterDuration => overlayEnterDuration;
  @override
  Duration get sheetExitDuration => overlayExitDuration;
  @override
  Duration get feedbackEnterDuration => overlayEnterDuration;
  @override
  Duration get feedbackExitDuration => overlayExitDuration;
  @override
  Duration get pagePushDuration => const Duration(milliseconds: 200);
  @override
  Duration get pagePopDuration => const Duration(milliseconds: 170);
  @override
  Duration get tabSwitchDuration => const Duration(milliseconds: 160);
  @override
  Duration get sessionDetailPushDuration => pagePushDuration;
  @override
  Duration get sessionDetailPopDuration => pagePopDuration;
  @override
  Duration get navigationCollapseDuration => const Duration(milliseconds: 160);
  @override
  Duration get navigationExpandDuration => const Duration(milliseconds: 180);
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
  Curve get iconTintCurve => Curves.easeOutCubic;
  @override
  Curve get cardFeedbackCurve => Curves.easeOutCubic;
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
  }) => Duration(milliseconds: pressed ? 70 : 110);

  // The volume panel shares stationary button slots with the function bar.
  // Replace it directly: an opacity transition changes glyph compositing even
  // when layout and scale stay fixed, and retains an obsolete button subtree.
  @override
  Widget buildControlPanelTransition(
    Widget child, {
    required bool disableAnimations,
  }) => child;

  @override
  Widget buildPlaybackIconTransition(Widget child, double beginScale) =>
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 140),
        reverseDuration: const Duration(milliseconds: 100),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: child,
      );
}

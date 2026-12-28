import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';

part 'interaction_effects_android.dart';
part 'interaction_effects_windows.dart';

const kAppMotionFast = AppDesignTokens.defaultMotionFast;
const kAppPlaybackIconDuration = Duration(milliseconds: 240);

enum AppButtonFeedbackKind { icon, text, surface }

/// Platform presentation only. Gesture ownership and business state stay in
/// their existing widgets so choosing an effect cannot change an action.
abstract class AppInteractionEffects {
  const AppInteractionEffects();

  static AppInteractionEffects of(BuildContext context) =>
      forPlatform(Theme.of(context).platform);

  static AppInteractionEffects forPlatform(TargetPlatform platform) =>
      platform == TargetPlatform.windows
      ? const _WindowsInteractionEffects()
      : const _AndroidInteractionEffects();

  bool get animateDecorativeScale;
  bool get animateThemeReveal;
  Duration get menuEnterDuration;
  Duration get menuExitDuration;
  Duration get menuSwitchEnterDuration;
  Duration get menuSwitchExitDuration;
  Duration get overlayEnterDuration;
  Duration get overlayExitDuration;
  Duration get sheetEnterDuration;
  Duration get sheetExitDuration;
  Duration get feedbackEnterDuration;
  Duration get feedbackExitDuration;
  Duration get pagePushDuration;
  Duration get pagePopDuration;
  Duration get tabSwitchDuration;
  Duration get sessionDetailPushDuration;
  Duration get sessionDetailPopDuration;
  Duration get navigationCollapseDuration;
  Duration get navigationExpandDuration;
  Curve get overlayCurve;
  Curve get overlayReverseCurve;
  Curve get menuReverseCurve;
  Curve get menuBackdropCurve;
  Curve get menuBackdropReverseCurve;
  Curve get dropdownReverseCurve;
  Curve get iconTintCurve;
  Curve get cardFeedbackCurve;
  double get menuBeginScale;
  double get selectionMenuBeginScale;
  Curve menuScaleCurve({required bool pointerAnchored});
  double iconPressScale({required bool transport});
  double? textPressScale({required bool scaleOnPress});
  double get surfacePressScale;
  Duration buttonDuration(
    AppButtonFeedbackKind kind, {
    required bool pressed,
    bool transport = false,
  });
  Widget buildPlaybackIconTransition(Widget child, double beginScale);
  Widget buildControlPanelTransition(
    Widget child, {
    required bool disableAnimations,
  });
  Widget buildScaleTransition({
    required Animation<double> scale,
    Alignment alignment = Alignment.center,
    required Widget child,
  });
}

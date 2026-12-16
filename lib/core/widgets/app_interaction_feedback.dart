import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ui/app_interaction_feedback_settings.dart';

enum AppInteractionFeedbackType { tap, selection, confirmation, destructive }

abstract final class AppInteractionFeedback {
  static bool get hapticFeedbackEnabled =>
      AppInteractionFeedbackSettings.hapticFeedbackEnabled;

  static set hapticFeedbackEnabled(bool value) {
    AppInteractionFeedbackSettings.hapticFeedbackEnabled = value;
  }

  static DateTime? _lastContinuousFeedbackAt;
  static Object? _lastContinuousValue;

  static Future<void> trigger(AppInteractionFeedbackType type) {
    if (defaultTargetPlatform == TargetPlatform.windows ||
        !hapticFeedbackEnabled) {
      return Future<void>.value();
    }
    switch (type) {
      case AppInteractionFeedbackType.tap:
        return HapticFeedback.lightImpact();
      case AppInteractionFeedbackType.selection:
        return HapticFeedback.selectionClick();
      case AppInteractionFeedbackType.confirmation:
        return HapticFeedback.mediumImpact();
      case AppInteractionFeedbackType.destructive:
        return HapticFeedback.heavyImpact();
    }
  }

  static Future<void> continuous(
    Object value, {
    Duration interval = const Duration(milliseconds: 72),
  }) {
    if (defaultTargetPlatform == TargetPlatform.windows ||
        !hapticFeedbackEnabled) {
      return Future<void>.value();
    }
    final now = DateTime.now();
    final previousAt = _lastContinuousFeedbackAt;
    if (_lastContinuousValue == value ||
        (previousAt != null && now.difference(previousAt) < interval)) {
      return Future<void>.value();
    }
    _lastContinuousValue = value;
    _lastContinuousFeedbackAt = now;
    return HapticFeedback.selectionClick();
  }

  static void resetContinuous() {
    _lastContinuousFeedbackAt = null;
    _lastContinuousValue = null;
  }
}

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'session_cover_transition.dart';
import 'session_detail_exit.dart';

abstract interface class SessionDetailControls implements SessionDetailExit {
  static const double interactiveReadyThreshold = 0.9;

  GlobalKey<SessionCoverAnchorState> get detailCoverKey;
  ValueNotifier<bool>? segmentPanelExpandedNotifier;
  ui.Image? coverPreviewFor(String trackPath);
  bool hasHighResCoverPreview(String trackPath);
  void didChangeMetrics();
  Future<void> requestClose();
  void beginInteractiveDismiss(Animation<double> dragProgress);
  void endInteractiveDismiss();
  void setExitReleaseVelocity(double velocityFraction);
}

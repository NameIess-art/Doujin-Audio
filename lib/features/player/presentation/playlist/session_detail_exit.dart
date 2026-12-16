import 'package:flutter/widgets.dart';

/// Navigation can restore portrait before replacing the playback route.
abstract interface class SessionDetailExit implements PageRoute<void> {
  bool get requiresPortraitRestore;
  Future<void> prepareForExit();
}

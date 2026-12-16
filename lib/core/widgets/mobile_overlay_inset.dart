import 'package:flutter/widgets.dart';

enum MobileOverlayInsetAspect { bottomInset, menuOverlay, menuDismiss }

class MobileOverlayInset extends InheritedModel<MobileOverlayInsetAspect> {
  const MobileOverlayInset({
    super.key,
    required this.bottomInset,
    this.menuOverlayKey,
    this.menuDismiss,
    required super.child,
  });

  final double bottomInset;
  final GlobalKey<OverlayState>? menuOverlayKey;
  final ValueNotifier<VoidCallback?>? menuDismiss;

  static double of(BuildContext context) {
    final scope = InheritedModel.inheritFrom<MobileOverlayInset>(
      context,
      aspect: MobileOverlayInsetAspect.bottomInset,
    );
    return scope?.bottomInset ?? 0;
  }

  static OverlayState? menuOverlayOf(BuildContext context) {
    final scope = InheritedModel.inheritFrom<MobileOverlayInset>(
      context,
      aspect: MobileOverlayInsetAspect.menuOverlay,
    );
    return scope?.menuOverlayKey?.currentState;
  }

  static ValueNotifier<VoidCallback?>? menuDismissOf(BuildContext context) =>
      InheritedModel.inheritFrom<MobileOverlayInset>(
        context,
        aspect: MobileOverlayInsetAspect.menuDismiss,
      )?.menuDismiss;

  @override
  bool updateShouldNotify(MobileOverlayInset oldWidget) {
    return oldWidget.bottomInset != bottomInset ||
        oldWidget.menuOverlayKey != menuOverlayKey ||
        oldWidget.menuDismiss != menuDismiss;
  }

  @override
  bool updateShouldNotifyDependent(
    MobileOverlayInset oldWidget,
    Set<MobileOverlayInsetAspect> dependencies,
  ) {
    return (dependencies.contains(MobileOverlayInsetAspect.bottomInset) &&
            oldWidget.bottomInset != bottomInset) ||
        (dependencies.contains(MobileOverlayInsetAspect.menuOverlay) &&
            oldWidget.menuOverlayKey != menuOverlayKey) ||
        (dependencies.contains(MobileOverlayInsetAspect.menuDismiss) &&
            oldWidget.menuDismiss != menuDismiss);
  }
}

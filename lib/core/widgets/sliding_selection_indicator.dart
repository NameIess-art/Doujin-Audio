import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app_transitions.dart';
import 'interaction_effects.dart';

class SlidingSelectionIndicator extends StatelessWidget {
  const SlidingSelectionIndicator({
    super.key,
    required this.index,
    required this.layoutKey,
    this.overridePosition,
    required this.builder,
    required this.child,
  });

  final int index;
  final Object layoutKey;
  final double? overridePosition;
  final ValueWidgetBuilder<double> builder;
  final Widget child;

  static const shape = StadiumBorder();

  static Color fill(Color accent, {Brightness? brightness}) {
    final alpha = switch (brightness) {
      Brightness.light => 0.14,
      Brightness.dark => 0.20,
      null => 0.16,
    };
    return accent.withValues(alpha: alpha);
  }

  static Rect? rectAt(double position, Rect? Function(int) slotAt) {
    final lower = position.floor();
    final from = slotAt(lower);
    if (from == null || position == lower) return from;
    final to = slotAt(lower + 1);
    if (to == null) return null;
    return Rect.lerp(from, to, position - lower);
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final effects = AppInteractionEffects.of(context);
    final dragging = overridePosition != null;
    final target = overridePosition ?? (index < 0 ? 0.0 : index.toDouble());
    return TweenAnimationBuilder<double>(
      key: ValueKey((layoutKey, reduceMotion)),
      tween: Tween(end: target),
      duration: dragging || reduceMotion
          ? Duration.zero
          : (isWindows ? effects.tabSwitchDuration : kAppMotionFast),
      curve: isWindows ? effects.overlayCurve : kAppSpringCurve,
      builder: builder,
      child: child,
    );
  }
}

class SlidingSelectionPainter extends CustomPainter {
  SlidingSelectionPainter({
    required this.containerKey,
    required this.slots,
    required this.position,
    required this.accentColor,
    this.brightness,
    this.visible = true,
    this.layoutSignature,
    this.width,
    this.scrollOffset,
  }) : super(repaint: scrollOffset);

  final GlobalKey containerKey;
  final List<GlobalKey> slots;
  final double position;
  final Color accentColor;
  final Brightness? brightness;
  final bool visible;
  final Object? layoutSignature;
  final double? width;
  final ValueListenable<double>? scrollOffset;

  @override
  void paint(Canvas canvas, Size size) {
    if (!visible) return;
    final container = containerKey.currentContext?.findRenderObject();
    if (container is! RenderBox || !container.attached || !container.hasSize) {
      return;
    }

    Rect? firstSlot;
    Rect? slotAt(int index) {
      if (index < 0 || index >= slots.length) return null;
      final box = slots[index].currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return null;
      final rect = box.localToGlobal(Offset.zero, ancestor: container) & box.size;
      if (index == 0) firstSlot = rect;
      return rect;
    }

    final slot = SlidingSelectionIndicator.rectAt(position, slotAt);
    if (slot == null) return;
    final rect = Rect.fromLTWH(
      slot.left,
      slot.top,
      width ?? slot.width,
      slot.height,
    );
    canvas.save();
    final scroll = scrollOffset;
    if (scroll != null) {
      final first = firstSlot ?? slotAt(0);
      if (first != null) {
        // The rail's fixed controls sit above its scroll viewport.
        final top = (first.top + scroll.value).clamp(0.0, size.height);
        canvas.clipRect(Rect.fromLTRB(0, top, size.width, size.height));
      }
    }
    final resolvedBrightness =
        brightness ??
        (containerKey.currentContext == null
            ? null
            : Theme.of(containerKey.currentContext!).brightness);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide / 2)),
      Paint()
        ..color = SlidingSelectionIndicator.fill(
          accentColor,
          brightness: resolvedBrightness,
        ),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(SlidingSelectionPainter oldDelegate) =>
      oldDelegate.containerKey != containerKey ||
      oldDelegate.position != position ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.brightness != brightness ||
      oldDelegate.visible != visible ||
      oldDelegate.layoutSignature != layoutSignature ||
      oldDelegate.width != width ||
      oldDelegate.scrollOffset != scrollOffset ||
      !listEquals(oldDelegate.slots, slots);
}

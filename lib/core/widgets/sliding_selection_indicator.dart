import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../ui/app_styles.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';

enum SlidingSelectionStyle { pill, underline, roundedRect }

class SlidingSelectionIndicator extends StatefulWidget {
  const SlidingSelectionIndicator({
    super.key,
    required this.index,
    required this.layoutKey,
    this.dragPosition,
    required this.builder,
    required this.child,
  });

  final int index;
  final Object layoutKey;
  final ValueListenable<double?>? dragPosition;
  final ValueWidgetBuilder<Animation<double>> builder;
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
  State<SlidingSelectionIndicator> createState() => _SelectionMotionState();
}

class _SelectionMotionState extends State<SlidingSelectionIndicator>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: _target,
  );
  late Duration _duration;
  late Curve _curve;
  double? _settlingAt;

  double get _target =>
      widget.dragPosition?.value ??
      (widget.index < 0 ? 0.0 : widget.index.toDouble());

  @override
  void initState() {
    super.initState();
    widget.dragPosition?.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final windows = Theme.of(context).platform == TargetPlatform.windows;
    final effects = AppInteractionEffects.of(context);
    _duration =
        MediaQuery.disableAnimationsOf(context) ||
            !TickerMode.valuesOf(context).enabled
        ? Duration.zero
        : windows
        ? effects.tabSwitchDuration
        : kAppMotionFast;
    _curve = windows ? effects.overlayCurve : kAppSpringCurve;
    _sync();
  }

  @override
  void didUpdateWidget(SlidingSelectionIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dragPosition != widget.dragPosition) {
      oldWidget.dragPosition?.removeListener(_sync);
      widget.dragPosition?.addListener(_sync);
    }
    if (oldWidget.layoutKey != widget.layoutKey) {
      _jump(_target);
    } else {
      _sync();
    }
  }

  void _jump(double target) {
    _settlingAt = null;
    if (_position.isAnimating || _position.value != target) {
      _position.value = target;
    }
  }

  // Pointer samples and animation ticks go straight to paint/layout. Keep a
  // single animation identity when switching between drag and settling.
  void _sync() {
    final target = _target;
    if (widget.dragPosition?.value != null || _duration == Duration.zero) {
      _jump(target);
    } else if (_position.value == target) {
      _jump(target);
    } else if (_settlingAt != target || !_position.isAnimating) {
      _settlingAt = target;
      _position.animateTo(target, duration: _duration, curve: _curve);
    }
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _position.view, widget.child);

  @override
  void dispose() {
    widget.dragPosition?.removeListener(_sync);
    _position.dispose();
    super.dispose();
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
    this.railWidth,
    this.railInset = 0,
    this.scrollOffset,
    this.style = SlidingSelectionStyle.pill,
    this.cornerRadius = AppRadius.small,
    this.underlineThickness = 2.5,
    this.underlineHorizontalInset = 10.0,
  }) : super(repaint: Listenable.merge([position, scrollOffset, railWidth]));

  final GlobalKey containerKey;
  final List<GlobalKey> slots;
  final Animation<double> position;
  final Color accentColor;
  final Brightness? brightness;
  final bool visible;
  final Object? layoutSignature;
  final ValueListenable<double>? railWidth;
  final double railInset;
  final ValueListenable<double>? scrollOffset;
  final SlidingSelectionStyle style;
  final double cornerRadius;
  final double underlineThickness;
  final double underlineHorizontalInset;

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
      final rect =
          box.localToGlobal(Offset.zero, ancestor: container) & box.size;
      if (index == 0) firstSlot = rect;
      return rect;
    }

    final slot = SlidingSelectionIndicator.rectAt(position.value, slotAt);
    if (slot == null) return;
    final rect = Rect.fromLTWH(
      slot.left,
      slot.top,
      railWidth == null ? slot.width : railWidth!.value - railInset,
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
    switch (style) {
      case SlidingSelectionStyle.pill:
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide / 2)),
          Paint()
            ..color = SlidingSelectionIndicator.fill(
              accentColor,
              brightness: resolvedBrightness,
            ),
        );
      case SlidingSelectionStyle.roundedRect:
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(cornerRadius)),
          Paint()
            ..color = SlidingSelectionIndicator.fill(
              accentColor,
              brightness: resolvedBrightness,
            ),
        );
      case SlidingSelectionStyle.underline:
        final inset = math.min(
          underlineHorizontalInset,
          math.max(0.0, (rect.width - 16.0) / 2),
        );
        final barRect = Rect.fromLTWH(
          rect.left + inset,
          rect.bottom - underlineThickness,
          math.max(0.0, rect.width - inset * 2),
          underlineThickness,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            barRect,
            Radius.circular(underlineThickness / 2),
          ),
          Paint()..color = accentColor,
        );
    }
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
      oldDelegate.railWidth != railWidth ||
      oldDelegate.railInset != railInset ||
      oldDelegate.scrollOffset != scrollOffset ||
      oldDelegate.style != style ||
      oldDelegate.cornerRadius != cornerRadius ||
      oldDelegate.underlineThickness != underlineThickness ||
      oldDelegate.underlineHorizontalInset != underlineHorizontalInset ||
      !listEquals(oldDelegate.slots, slots);
}

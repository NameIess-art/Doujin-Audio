import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'app_edge_fade_mask.dart';
import 'windows_horizontal_wheel_scroll.dart';
import 'windows_smooth_scroll_controller.dart';

class HorizontalEdgeFadeScroll extends StatefulWidget {
  const HorizontalEdgeFadeScroll({
    super.key,
    required this.builder,
    this.controller,
    this.absorbScrollNotifications = false,
  });

  final Widget Function(ScrollController controller) builder;
  final ScrollController? controller;
  final bool absorbScrollNotifications;

  @override
  State<HorizontalEdgeFadeScroll> createState() =>
      _HorizontalEdgeFadeScrollState();
}

class _HorizontalEdgeFadeScrollState extends State<HorizontalEdgeFadeScroll> {
  // Inline rows share the enclosing list's PageStorage key, not its offset.
  ScrollController? _ownedController;
  ScrollController get _controller =>
      widget.controller ??
      (_ownedController ??= WindowsSmoothScrollController(
        keepScrollOffset: false,
      ));
  bool _fadeLeft = false;
  bool _fadeRight = false;
  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  void _updateEdges(ScrollMetrics metrics) {
    if (metrics.axis != Axis.horizontal) return;
    final reversed = metrics.axisDirection == AxisDirection.left;
    final fadeLeft =
        (reversed ? metrics.extentAfter : metrics.extentBefore) > 0.5;
    final fadeRight =
        (reversed ? metrics.extentBefore : metrics.extentAfter) > 0.5;
    if (_fadeLeft == fadeLeft && _fadeRight == fadeRight) return;
    setState(() {
      _fadeLeft = fadeLeft;
      _fadeRight = fadeRight;
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget buildContent(ScrollController controller) => ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: PointerDeviceKind.values.toSet(),
        scrollbars: false,
      ),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _updateEdges(notification.metrics);
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification.depth != 0) return false;
            _updateEdges(notification.metrics);
            return widget.absorbScrollNotifications;
          },
          child: AppDirectionalEdgeFadeMask(
            axis: Axis.horizontal,
            fadeStart: _fadeLeft,
            fadeEnd: _fadeRight,
            fadeFraction: 0.06,
            paintOverlap: 1,
            child: widget.builder(controller),
          ),
        ),
      ),
    );
    return defaultTargetPlatform == TargetPlatform.windows
        ? WindowsHorizontalWheelScroll(
            controller: _controller,
            builder: buildContent,
          )
        : buildContent(_controller);
  }
}

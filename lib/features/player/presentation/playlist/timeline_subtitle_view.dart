import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/media/subtitle_parser.dart';
import '../../../../core/media/time_text_formatters.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_tap_highlight.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/interaction_effects.dart';
import '../../../../core/widgets/scroll_activity_gate.dart';
import '../../../../core/widgets/scroll_to_top_list.dart';
import '../../../../core/widgets/windows_smooth_scroll_controller.dart';
import 'playlist_shared_helpers.dart';

class _DashedLinePainter extends CustomPainter {
  const _DashedLinePainter({required this.color, this.fadeOutRight = false});

  static const double _dashWidth = 4.0;
  static const double _dashSpace = 4.0;
  static const double _strokeWidth = 1.0;

  final Color color;
  final bool fadeOutRight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;
    final paint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, 0),
        fadeOutRight
            ? <Color>[color, color.withValues(alpha: 0)]
            : <Color>[color.withValues(alpha: 0), color],
      )
      ..strokeWidth = _strokeWidth
      ..style = PaintingStyle.stroke;
    final y = size.height / 2;
    var startX = 0.0;
    while (startX < size.width) {
      final endX = min(startX + _dashWidth, size.width);
      canvas.drawLine(Offset(startX, y), Offset(endX, y), paint);
      startX += _dashWidth + _dashSpace;
    }
  }

  @override
  bool shouldRepaint(covariant _DashedLinePainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.fadeOutRight != fadeOutRight;
  }
}

class TimelineSubtitleView extends StatefulWidget {
  const TimelineSubtitleView({
    super.key,
    required this.cues,
    this.playbackSubtitleIndex = 0,
    this.playbackSubtitleIndexListenable,
    required this.onSeek,
    this.isLandscape = false,
    this.onInitialFrameReady,
  });

  final List<SubtitleCue> cues;
  final int playbackSubtitleIndex;
  final ValueListenable<int>? playbackSubtitleIndexListenable;
  final Future<void> Function(Duration position) onSeek;
  final bool isLandscape;
  final VoidCallback? onInitialFrameReady;

  @override
  State<TimelineSubtitleView> createState() => _TimelineSubtitleViewState();
}

class _TimelineSubtitleViewState extends State<TimelineSubtitleView> {
  @visibleForTesting
  int debugMeasuredCueCount = 0;
  @visibleForTesting
  int get debugFocusedIndex => _focusedIndex;
  static const int _unboundedWindowRadius = 30;
  static const int _windowExpansionSize = 12;
  static const int _windowExpansionThreshold = 4;
  static const int _maximumWindowLength =
      2 * (_unboundedWindowRadius + _windowExpansionSize) + 1;
  static const double _minimumItemExtent = 48;
  static const double _minimumViewportHeight = _minimumItemExtent * 2;
  static const double _textHorizontalPadding = 20;
  static const double _textVerticalPadding = 6;
  static const Duration _returnDelay = Duration(seconds: 3);
  static const Duration _focusHapticInterval = Duration(milliseconds: 110);

  // The first viewport supplies its exact cue positions before this attaches.
  late final WindowsSmoothScrollController _scrollController =
      WindowsSmoothScrollController(initialScrollOffset: _initialScrollOffset)
        ..addListener(_handleScrollOffsetChanged);
  late final ValueNotifier<int> _focusedIndexNotifier;
  int get _focusedIndex => _focusedIndexNotifier.value;
  set _focusedIndex(int value) => _focusedIndexNotifier.value = value;
  int _windowStart = 0;
  int _windowEnd = 0;
  List<double> _itemExtents = const <double>[];
  List<double> _itemMidpoints = const <double>[];
  List<double> _itemOffsets = const <double>[];
  double _maxItemExtent = _minimumItemExtent;
  double _viewportHeight = _minimumViewportHeight;
  double _leadingPadding = _minimumItemExtent / 2;
  double _trailingPadding = _minimumItemExtent / 2;
  double? _lastAvailableHeight;
  (Object, int, int, double, TextScaler, TextDirection, TextStyle)?
  _layoutSignature;
  Timer? _returnTimer;
  bool _isBrowsing = false;
  bool _isSnapping = false;
  bool _isProgrammaticScroll = false;
  int _scrollAnimationGen = 0;
  bool _isPointerDown = false;
  bool _snapScheduled = false;
  bool _layoutAlignmentScheduled = false;
  bool _initialFrameReady = false;
  int? _wheelTargetIndex;
  Rect? _cachedEdgeFadeBounds;
  bool? _cachedLandscape;
  ui.Shader? _cachedEdgeFadeShader;
  final _measuredCueExtents = <int, ({double extent, double unwrappedWidth})>{};

  int get _lastIndex => max(0, widget.cues.length - 1);
  int get _windowLength => _windowEnd - _windowStart;
  int get _currentPlaybackIndex =>
      widget.playbackSubtitleIndexListenable?.value ??
      widget.playbackSubtitleIndex;
  bool get _hasCurrentWindowLayout =>
      _layoutSignature?.$2 == _windowStart &&
      _layoutSignature?.$3 == _windowEnd;
  double get _initialScrollOffset {
    if (!_hasCurrentWindowLayout || !_windowContains(_focusedIndex)) return 0;
    final contentHeight =
        _leadingPadding + _itemOffsets.last + _trailingPadding;
    return _centerOffsetFor(
      _focusedIndex,
    ).clamp(0.0, max(0.0, contentHeight - _viewportHeight));
  }

  @override
  void initState() {
    super.initState();
    _focusedIndexNotifier = ValueNotifier<int>(
      widget.cues.isEmpty ? 0 : _currentPlaybackIndex.clamp(0, _lastIndex),
    );
    _resetWindowAround(_focusedIndex);
    widget.playbackSubtitleIndexListenable?.addListener(
      _handlePlaybackSubtitleIndexChanged,
    );
  }

  void _handlePlaybackSubtitleIndexChanged() {
    if (!mounted || widget.cues.isEmpty) return;
    final playbackIndex = _currentPlaybackIndex.clamp(0, _lastIndex);
    if (_isBrowsing || _isPointerDown) {
      if (_focusedIndex == playbackIndex) {
        _returnTimer?.cancel();
        if (_isBrowsing) setState(() => _isBrowsing = false);
      }
      return;
    }
    if (_focusedIndex == playbackIndex) return;
    _focusedIndex = playbackIndex;
    final windowReset = !_windowContains(playbackIndex);
    if (windowReset) {
      setState(() {
        _resetWindowAround(playbackIndex);
      });
    } else {
      _extendWindowNearFocusedIndex();
    }
    if (!_initialFrameReady && widget.onInitialFrameReady != null) {
      _scheduleLayoutAlignment();
      return;
    }
    if (windowReset) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_isBrowsing &&
            !_isPointerDown &&
            widget.cues.isNotEmpty) {
          _scrollToIndex(playbackIndex, animate: false);
        }
      });
    } else {
      _scrollToIndex(playbackIndex);
    }
  }

  @override
  void didUpdateWidget(covariant TimelineSubtitleView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playbackSubtitleIndexListenable !=
        widget.playbackSubtitleIndexListenable) {
      oldWidget.playbackSubtitleIndexListenable?.removeListener(
        _handlePlaybackSubtitleIndexChanged,
      );
      widget.playbackSubtitleIndexListenable?.addListener(
        _handlePlaybackSubtitleIndexChanged,
      );
    }
    if (widget.cues.isEmpty) {
      _returnTimer?.cancel();
      _returnTimer = null;
      _isBrowsing = false;
      _wheelTargetIndex = null;
      _focusedIndex = 0;
      _resetWindowAround(0);
      return;
    }
    final playbackIndex = _currentPlaybackIndex.clamp(0, _lastIndex);
    if (!identical(oldWidget.cues, widget.cues)) {
      if (_layoutSignature != null && _scrollController.isWheelScrolling) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _wheelTargetIndex == null && widget.cues.isNotEmpty) {
            _scrollToIndex(_focusedIndex, animate: false);
          }
        });
      }
      _focusedIndex = playbackIndex;
      _wheelTargetIndex = null;
      _resetWindowAround(playbackIndex);
      return;
    }
    if (_isBrowsing || _isPointerDown) {
      if (_focusedIndex == playbackIndex) {
        _returnTimer?.cancel();
        _isBrowsing = false;
      }
      return;
    }
    final oldPlaybackIndex =
        oldWidget.playbackSubtitleIndexListenable?.value ??
        oldWidget.playbackSubtitleIndex;
    if (oldPlaybackIndex != _currentPlaybackIndex) {
      _focusedIndex = playbackIndex;
      final windowReset = !_windowContains(playbackIndex);
      if (windowReset) {
        _resetWindowAround(playbackIndex);
      }
      _extendWindowNearFocusedIndex(inBuildOrUpdate: true);
      if (!_initialFrameReady && widget.onInitialFrameReady != null) {
        _scheduleLayoutAlignment();
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_isBrowsing &&
            !_isPointerDown &&
            widget.cues.isNotEmpty) {
          _scrollToIndex(playbackIndex, animate: !windowReset);
        }
      });
    }
  }

  @override
  void dispose() {
    _scrollAnimationGen++;
    _returnTimer?.cancel();
    widget.playbackSubtitleIndexListenable?.removeListener(
      _handlePlaybackSubtitleIndexChanged,
    );
    _cachedEdgeFadeShader = null;
    _cachedEdgeFadeBounds = null;
    _cachedLandscape = null;
    _focusedIndexNotifier.dispose();
    _scrollController
      ..removeListener(_handleScrollOffsetChanged)
      ..dispose();
    super.dispose();
  }

  void _handlePointerDown(PointerDownEvent event) {
    _isPointerDown = true;
    _wheelTargetIndex = null;
    _scrollAnimationGen++;
    _isProgrammaticScroll = false;
    _returnTimer?.cancel();
  }

  void _handlePointerReleased(PointerEvent event) {
    _isPointerDown = false;
    if (_isBrowsing) _scheduleImmediateSnap();
  }

  void _handlePointerSignal(PointerSignalEvent signal) {
    if (defaultTargetPlatform == TargetPlatform.windows &&
        signal is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(signal, (event) {
        final scrollEvent = event as PointerScrollEvent;
        if (scrollEvent.scrollDelta.dy == 0) return;
        final delta = scrollEvent.scrollDelta.dy > 0 ? 1 : -1;
        _scrollByOneLine(delta);
      });
    }
  }

  void _scrollByOneLine(int delta) {
    if (widget.cues.isEmpty) return;
    final baseIndex = _wheelTargetIndex ?? _focusedIndex;
    final nextIndex = (baseIndex + delta).clamp(0, _lastIndex);
    if (nextIndex == _focusedIndex && _wheelTargetIndex == nextIndex) return;
    _wheelTargetIndex = nextIndex;
    _browseToIndex(nextIndex, fromWheel: true);
  }

  void _browseToIndex(int index, {bool fromWheel = false}) {
    if (widget.cues.isEmpty) return;
    _returnTimer?.cancel();
    if (!_isBrowsing) {
      AppInteractionFeedback.resetContinuous();
      setState(() => _isBrowsing = true);
    }
    _scrollToIndex(index, fromWheel: fromWheel);

    unawaited(
      AppInteractionFeedback.continuous(
        '${widget.key}:$_focusedIndex',
        interval: _focusHapticInterval,
      ),
    );

    final playbackIndex = _currentPlaybackIndex.clamp(0, _lastIndex);
    if (_focusedIndex == playbackIndex) {
      setState(() => _isBrowsing = false);
    } else {
      _returnTimer = Timer(_returnDelay, _returnToPlaybackSubtitle);
    }
  }

  void _scheduleImmediateSnap() {
    if (_snapScheduled || _isSnapping) return;
    _snapScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snapScheduled = false;
      if (mounted && _isBrowsing && !_isPointerDown) {
        _finishManualScroll();
      }
    });
  }

  void _handleScrollOffsetChanged() {
    if (!_scrollController.hasClients ||
        _isProgrammaticScroll ||
        _scrollController.isWheelScrolling ||
        _itemMidpoints.isEmpty ||
        !_hasCurrentWindowLayout) {
      return;
    }
    final viewportCenter = _scrollController.offset + (_viewportHeight / 2);
    final nextIndex = _windowStart + _nearestWindowItemIndex(viewportCenter);
    if (nextIndex == _focusedIndex || !mounted) return;
    _wheelTargetIndex = null;
    _focusedIndex = nextIndex;
    _extendWindowNearFocusedIndex();
    if (_isBrowsing) {
      unawaited(
        AppInteractionFeedback.continuous(
          '${widget.key}:$nextIndex',
          interval: _focusHapticInterval,
        ),
      );
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (_isProgrammaticScroll || _scrollController.isWheelScrolling) {
      return false;
    }
    // Resizing the subtitle viewport can restart a scroll activity in layout.
    // Let layout alignment handle it without entering manual browsing.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (notification is ScrollEndNotification && _isBrowsing) {
        _scheduleImmediateSnap();
      }
      return false;
    }
    if (notification is ScrollStartNotification ||
        (notification is ScrollUpdateNotification &&
            notification.scrollDelta != null &&
            notification.scrollDelta!.abs() > 0)) {
      _returnTimer?.cancel();
      if (!_isBrowsing) {
        AppInteractionFeedback.resetContinuous();
        setState(() => _isBrowsing = true);
      }
    } else if (notification is ScrollEndNotification) {
      _wheelTargetIndex = null;
      if (_isBrowsing && !_isPointerDown) {
        _finishManualScroll();
      }
    }
    return false;
  }

  void _finishManualScroll() {
    if (_isSnapping || !mounted || widget.cues.isEmpty) return;
    _isSnapping = true;
    try {
      _scrollToIndex(_focusedIndex);
    } finally {
      _isSnapping = false;
    }
    if (!mounted || !_isBrowsing || widget.cues.isEmpty) return;
    final playbackIndex = _currentPlaybackIndex.clamp(0, _lastIndex);
    if (_focusedIndex == playbackIndex) {
      setState(() => _isBrowsing = false);
      return;
    }
    _returnTimer?.cancel();
    _returnTimer = Timer(_returnDelay, _returnToPlaybackSubtitle);
  }

  void _returnToPlaybackSubtitle() {
    _returnTimer = null;
    _wheelTargetIndex = null;
    if (!mounted || widget.cues.isEmpty) return;
    final playbackIndex = _currentPlaybackIndex.clamp(0, _lastIndex);
    setState(() => _isBrowsing = false);
    _scrollToIndex(playbackIndex);
  }

  void _scrollToIndex(
    int index, {
    bool fromWheel = false,
    bool animate = true,
  }) {
    if (widget.cues.isEmpty) return;
    final targetIndex = index.clamp(0, _lastIndex);
    final windowReset = !_windowContains(targetIndex);
    if (_focusedIndex != targetIndex) {
      _focusedIndex = targetIndex;
    }
    if (windowReset) {
      setState(() {
        _resetWindowAround(targetIndex);
      });
    }
    _extendWindowNearFocusedIndex();
    if (!_scrollController.hasClients ||
        _itemMidpoints.isEmpty ||
        !_hasCurrentWindowLayout) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.cues.isNotEmpty &&
            (!fromWheel || _wheelTargetIndex == targetIndex)) {
          _scrollToIndex(
            targetIndex,
            fromWheel: fromWheel,
            animate: animate && !windowReset,
          );
        }
      });
      return;
    }
    final position = _scrollController.position;
    final targetOffset = _centerOffsetFor(
      targetIndex,
    ).clamp(position.minScrollExtent, position.maxScrollExtent).toDouble();
    final gen = ++_scrollAnimationGen;
    if (fromWheel) {
      _isProgrammaticScroll = true;
      try {
        _scrollController.scrollWheelTo(targetOffset);
      } finally {
        if (_scrollAnimationGen == gen) {
          _isProgrammaticScroll = false;
        }
      }
      return;
    }
    final delta = (_scrollController.offset - targetOffset).abs();
    if (!_scrollController.isWheelScrolling && delta < 0.05) {
      _isProgrammaticScroll = false;
      return;
    }
    final shouldAnimate =
        animate &&
        !windowReset &&
        delta >= 0.5 &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!shouldAnimate) {
      _isProgrammaticScroll = true;
      try {
        _scrollController.jumpTo(targetOffset);
      } finally {
        if (_scrollAnimationGen == gen) {
          _isProgrammaticScroll = false;
        }
      }
      return;
    }
    _isProgrammaticScroll = true;
    final adaptiveMs = (210 + delta / 3.2).round().clamp(210, 320);
    unawaited(
      _scrollController
          .animateTo(
            targetOffset,
            duration: Duration(milliseconds: adaptiveMs),
            curve: kAppSpringCurve,
          )
          .whenComplete(() {
            if (_scrollAnimationGen == gen) {
              _isProgrammaticScroll = false;
            }
          }),
    );
  }

  void _seekToFocusedSubtitle() {
    _wheelTargetIndex = null;
    _returnTimer?.cancel();
    if (_isBrowsing) {
      setState(() => _isBrowsing = false);
    }
    if (widget.cues.isEmpty ||
        _focusedIndex < 0 ||
        _focusedIndex >= widget.cues.length) {
      return;
    }
    unawaited(widget.onSeek(widget.cues[_focusedIndex].start));
  }

  int _nearestWindowItemIndex(double viewportCenter) {
    final target = viewportCenter - _leadingPadding;
    var low = 0;
    var high = _itemMidpoints.length;
    while (low < high) {
      final mid = low + ((high - low) >> 1);
      if (_itemMidpoints[mid] < target) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low == 0) return 0;
    if (low == _itemMidpoints.length) return _itemMidpoints.length - 1;
    final previous = low - 1;
    return target - _itemMidpoints[previous] <= _itemMidpoints[low] - target
        ? previous
        : low;
  }

  bool _windowContains(int index) =>
      index >= _windowStart && index < _windowEnd;

  double _centerOffsetFor(int index) =>
      _leadingPadding +
      _itemMidpoints[index - _windowStart] -
      (_viewportHeight / 2);

  static int _expansionThreshold(double viewportHeight) =>
      (viewportHeight / (2 * _minimumItemExtent)).ceil() +
      _windowExpansionThreshold;

  void _resetWindowAround(int index, {int? radius}) {
    if (widget.cues.isEmpty) {
      _windowStart = 0;
      _windowEnd = 0;
      _invalidateLayoutMetrics();
      return;
    }
    final targetIndex = index.clamp(0, _lastIndex);
    final windowRadius = radius ?? _expansionThreshold(_viewportHeight) + 1;
    _windowStart = max(0, targetIndex - windowRadius);
    _windowEnd = min(widget.cues.length, targetIndex + windowRadius + 1);
    _invalidateLayoutMetrics();
  }

  void _extendWindowNearFocusedIndex({bool inBuildOrUpdate = false}) {
    if (widget.cues.isEmpty) return;
    final threshold = _expansionThreshold(_viewportHeight);
    var nextStart = _windowStart;
    var nextEnd = _windowEnd;
    if (_focusedIndex - _windowStart <= threshold) {
      nextStart = max(0, _windowStart - _windowExpansionSize);
    }
    if ((_windowEnd - 1) - _focusedIndex <= threshold) {
      nextEnd = min(widget.cues.length, _windowEnd + _windowExpansionSize);
    }
    if (nextStart == _windowStart && nextEnd == _windowEnd) return;
    final maximumLength = max(
      _maximumWindowLength,
      2 * (threshold + _windowExpansionSize) + 1,
    );
    if (nextEnd - nextStart > maximumLength) {
      // Recycle the distant edge while keeping enough rows around the viewport.
      if (nextEnd > _windowEnd) {
        nextStart = nextEnd - maximumLength;
      } else {
        nextEnd = nextStart + maximumLength;
      }
    }
    if (inBuildOrUpdate) {
      _windowStart = nextStart;
      _windowEnd = nextEnd;
      return;
    }
    setState(() {
      _windowStart = nextStart;
      _windowEnd = nextEnd;
    });
  }

  void _invalidateLayoutMetrics() {
    _layoutSignature = null;
    _lastAvailableHeight = null;
    _itemExtents = const <double>[];
    _itemMidpoints = const <double>[];
    _itemOffsets = const <double>[];
    _maxItemExtent = _minimumItemExtent;
  }

  static TextStyle _layoutMetricsStyle(TextStyle style) => TextStyle(
    fontFamily: style.fontFamily,
    fontFamilyFallback: style.fontFamilyFallback,
    fontSize: style.fontSize,
    fontWeight: style.fontWeight,
    fontStyle: style.fontStyle,
    letterSpacing: style.letterSpacing,
    wordSpacing: style.wordSpacing,
    textBaseline: style.textBaseline,
    height: style.height,
    leadingDistribution: style.leadingDistribution,
    locale: style.locale,
    fontFeatures: style.fontFeatures,
    fontVariations: style.fontVariations,
    overflow: style.overflow,
  );

  ({double extent, double unwrappedWidth}) _measureCueExtent(
    SubtitleCue cue, {
    required TextPainter painter,
    required double textWidth,
    required TextStyle textStyle,
  }) {
    assert(() {
      debugMeasuredCueCount++;
      return true;
    }());
    painter
      ..text = TextSpan(text: cue.text, style: textStyle)
      ..layout(maxWidth: textWidth);
    var height = painter.height;
    var width = painter.maxIntrinsicWidth;
    final original = _secondaryText(cue);
    if (original != null) {
      painter
        ..text = TextSpan(text: original, style: _secondaryStyle(textStyle))
        ..layout(maxWidth: textWidth);
      height += 4 + painter.height;
      width = max(width, painter.maxIntrinsicWidth);
    }
    return (
      extent: max(_minimumItemExtent, height * 1.03 + _textVerticalPadding * 2),
      unwrappedWidth: width.ceilToDouble(),
    );
  }

  void _updateItemLayoutMetrics(List<double> itemExtents) {
    if (itemExtents.isEmpty) {
      _itemExtents = const [];
      _itemMidpoints = const [];
      _itemOffsets = const [];
      _maxItemExtent = _minimumItemExtent;
      return;
    }
    var offset = 0.0;
    var maxExtent = _minimumItemExtent;
    final itemMidpoints = <double>[];
    final itemOffsets = <double>[offset];
    for (final extent in itemExtents) {
      if (extent > maxExtent) maxExtent = extent;
      itemMidpoints.add(offset + (extent / 2));
      offset += extent;
      itemOffsets.add(offset);
    }
    _itemExtents = itemExtents;
    _itemMidpoints = itemMidpoints;
    _itemOffsets = itemOffsets;
    _maxItemExtent = maxExtent;
  }

  void _updateViewportMetrics(double? availableHeight) {
    _lastAvailableHeight = availableHeight;
    if (_itemExtents.isEmpty) {
      _viewportHeight = (availableHeight != null && availableHeight.isFinite)
          ? max(0.0, availableHeight)
          : _minimumViewportHeight;
      _leadingPadding = 0.0;
      _trailingPadding = 0.0;
      return;
    }
    final contentMinHeight = max(_minimumViewportHeight, _maxItemExtent);
    final viewportHeight = (availableHeight != null && availableHeight.isFinite)
        ? max(0.0, availableHeight)
        : contentMinHeight;
    _viewportHeight = viewportHeight;
    _leadingPadding = max(0.0, (viewportHeight - _itemExtents.first) / 2);
    _trailingPadding = max(0.0, (viewportHeight - _itemExtents.last) / 2);
  }

  void _scheduleLayoutAlignment() {
    if (_layoutAlignmentScheduled) return;
    _layoutAlignmentScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _layoutAlignmentScheduled = false;
      if (!mounted ||
          _isBrowsing ||
          _isPointerDown ||
          _isProgrammaticScroll ||
          _scrollController.isWheelScrolling ||
          !_scrollController.hasClients) {
        return;
      }
      if (!_windowContains(_focusedIndex) ||
          _itemMidpoints.length != _windowLength) {
        return;
      }
      final position = _scrollController.position;
      final targetOffset = _centerOffsetFor(
        _focusedIndex,
      ).clamp(position.minScrollExtent, position.maxScrollExtent).toDouble();
      if ((_scrollController.offset - targetOffset).abs() < 0.05) {
        if (!_initialFrameReady) {
          _initialFrameReady = true;
          widget.onInitialFrameReady?.call();
        }
        return;
      }
      _isProgrammaticScroll = true;
      try {
        _scrollController.jumpTo(targetOffset);
      } finally {
        _isProgrammaticScroll = false;
      }
      if (!_initialFrameReady && widget.onInitialFrameReady != null) {
        // A post-layout jump needs another frame to paint the aligned rows.
        _scheduleLayoutAlignment();
      }
    });
  }

  ui.Shader _resolveEdgeFadeShader(Rect bounds) {
    final isLandscape = widget.isLandscape;
    final topFadePx = isLandscape ? 32.0 : 18.0;
    final cached = _cachedEdgeFadeShader;
    if (cached != null &&
        _cachedEdgeFadeBounds == bounds &&
        _cachedLandscape == isLandscape) {
      return cached;
    }
    final fadeFraction = bounds.height > 0
        ? min(0.25, 32 / bounds.height)
        : 0.0;
    final shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: const [
        Colors.transparent,
        Colors.black,
        Colors.black,
        Colors.transparent,
      ],
      stops: [
        0,
        bounds.height > 0 ? min(0.25, topFadePx / bounds.height) : 0,
        1 - fadeFraction,
        1,
      ],
    ).createShader(bounds);
    _cachedEdgeFadeBounds = bounds;
    _cachedLandscape = isLandscape;
    _cachedEdgeFadeShader = shader;
    return shader;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final highContrast =
        tokens.highContrast || MediaQuery.highContrastOf(context);
    final textLeftInset = widget.isLandscape
        ? landscapeDetailTextInset
        : _textHorizontalPadding;
    final baseTextStyle =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final focusedTextStyle = baseTextStyle.copyWith(
      color: cs.primary,
      fontWeight: FontWeight.w700,
      fontSize: 16,
      height: 1.3,
    );
    final unfocusedColor = cs.onSurface.withValues(
      alpha: highContrast ? 0.78 : (isDark ? 0.56 : 0.54),
    );
    final unfocusedTextStyle = focusedTextStyle.copyWith(
      color: unfocusedColor,
      fontWeight: FontWeight.w500,
      fontSize: 14,
    );
    final emptyTextStyle = unfocusedTextStyle.copyWith(
      color: sessionDetailForeground(cs, SessionDetailForegroundLevel.medium),
    );
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);

    if (widget.cues.isEmpty) {
      return Center(
        key: const ValueKey('subtitle_empty'),
        child: Text(i18n.tr('no_subtitle_for_track'), style: emptyTextStyle),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrowLandscape =
            widget.isLandscape && constraints.maxWidth < 400;
        final leftInset = _isBrowsing && !widget.isLandscape
            ? min(86.0, constraints.maxWidth * 0.30)
            : textLeftInset;
        final rightInset = !_isBrowsing
            ? _textHorizontalPadding
            : widget.isLandscape
            ? min(narrowLandscape ? 110.0 : 148.0, constraints.maxWidth * 0.45)
            : 48.0;
        final textWidth = max(
          0.0,
          constraints.maxWidth - leftInset - rightInset,
        );
        final availableHeight = constraints.maxHeight.isFinite
            ? max(0.0, constraints.maxHeight)
            : null;
        final radius = availableHeight == null
            ? _unboundedWindowRadius
            : _expansionThreshold(availableHeight) + 1;
        if (_layoutSignature == null) {
          // Measure just enough rows to fill this viewport in both directions
          // and start scrolling before the window needs to expand.
          _resetWindowAround(_focusedIndex, radius: radius);
        } else if (availableHeight != null &&
            availableHeight > _viewportHeight) {
          _windowStart = min(_windowStart, max(0, _focusedIndex - radius));
          _windowEnd = max(
            _windowEnd,
            min(widget.cues.length, _focusedIndex + radius + 1),
          );
        }
        final textScaler = MediaQuery.textScalerOf(context);
        final textDirection = Directionality.of(context);
        // Strip color/paint-only properties and availableHeight so theme color
        // transitions and vertical viewport animations (e.g., portrait segment
        // panel expand/collapse) reuse cached cue heights without re-running
        // TextPainter layout or rebuilding extent/offset lists every frame.
        final metricsStyle = _layoutMetricsStyle(focusedTextStyle);
        final layoutSignature = (
          widget.cues,
          _windowStart,
          _windowEnd,
          textWidth,
          textScaler,
          textDirection,
          metricsStyle,
        );
        final heightChanged = _lastAvailableHeight != availableHeight;
        if (_layoutSignature != layoutSignature) {
          final previous = _layoutSignature;
          final sameText =
              previous != null &&
              identical(previous.$1, widget.cues) &&
              previous.$5 == textScaler &&
              previous.$6 == textDirection &&
              previous.$7 == metricsStyle;
          final canReuse = sameText && previous.$4 == textWidth;
          if (!sameText) {
            _measuredCueExtents.clear();
          } else if (!canReuse) {
            // An unwrapped paragraph has the same height at either width.
            final narrower = min(previous.$4, textWidth);
            _measuredCueExtents.removeWhere(
              (_, metrics) => metrics.unwrappedWidth > narrower,
            );
          }
          final previousMidpoint =
              sameText &&
                  _focusedIndex >= previous.$2 &&
                  _focusedIndex < previous.$3
              ? _leadingPadding + _itemMidpoints[_focusedIndex - previous.$2]
              : null;
          _layoutSignature = layoutSignature;
          TextPainter? sharedPainter;
          final List<double> itemExtents;
          try {
            itemExtents = <double>[
              for (var index = _windowStart; index < _windowEnd; index++)
                (_measuredCueExtents[index] ??= _measureCueExtent(
                  widget.cues[index],
                  painter: sharedPainter ??= TextPainter(
                    textAlign: TextAlign.center,
                    textDirection: textDirection,
                    textScaler: textScaler,
                  ),
                  textWidth: textWidth,
                  textStyle: metricsStyle,
                )).extent,
            ];
          } finally {
            sharedPainter?.dispose();
          }
          _updateItemLayoutMetrics(itemExtents);
          _updateViewportMetrics(availableHeight);
          if (sameText && !canReuse && _isProgrammaticScroll) {
            // Browsing reserves space for the seek control, which can rewrap earlier cues.
            // Re-target after layout so scrolling finishes at the new midpoint.
            final generation = _scrollAnimationGen;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  generation == _scrollAnimationGen &&
                  _scrollController.hasClients) {
                _scrollToIndex(_focusedIndex);
              }
            });
          }
          if (previousMidpoint != null &&
              _scrollController.hasClients &&
              !heightChanged) {
            // Rebase the scroll position before paint when the leading rows
            // change. The dimension update also reanchors a ballistic fling.
            final nextCenter =
                _leadingPadding + _itemMidpoints[_focusedIndex - _windowStart];
            final shift = nextCenter - previousMidpoint;
            if (shift != 0) {
              final position = _scrollController.position;
              position
                ..correctPixels(position.pixels + shift)
                ..correctBy(0);
            }
          } else {
            _scheduleLayoutAlignment();
          }
        } else if (heightChanged) {
          // Only viewport height changed: update padding/viewport in O(1)
          // without rebuilding item extents or scheduling redundant jumpTo()
          // storms when the centered offset is unchanged.
          _updateViewportMetrics(availableHeight);
          if (!_scrollController.hasClients) {
            _scheduleLayoutAlignment();
          } else if (_windowContains(_focusedIndex) &&
              _itemMidpoints.length == _windowLength) {
            final contentHeight =
                _leadingPadding + _itemOffsets.last + _trailingPadding;
            final maxExtent = max(0.0, contentHeight - _viewportHeight);
            final targetOffset = _centerOffsetFor(
              _focusedIndex,
            ).clamp(0.0, maxExtent).toDouble();
            if ((_scrollController.offset - targetOffset).abs() >= 0.5) {
              _scheduleLayoutAlignment();
            }
          }
        }
        return SizedBox(
          key: const ValueKey('subtitle_timeline_viewport'),
          width: double.infinity,
          height: _viewportHeight,
          child: ClipRect(
            child: Listener(
              onPointerDown: _handlePointerDown,
              onPointerUp: _handlePointerReleased,
              onPointerCancel: _handlePointerReleased,
              child: Stack(
                children: [
                  RepaintBoundary(
                    child: ShaderMask(
                      key: const ValueKey('subtitle_timeline_edge_fade'),
                      blendMode: BlendMode.dstIn,
                      shaderCallback: _resolveEdgeFadeShader,
                      child: ScrollActivityGate(
                        child: NotificationListener<ScrollNotification>(
                          onNotification: _handleScrollNotification,
                          child: ScrollConfiguration(
                            behavior: ScrollConfiguration.of(
                              context,
                            ).copyWith(scrollbars: false),
                            child: RepaintBoundary(
                              child: ScrollToTopListView.builder(
                                key: const ValueKey('subtitle_timeline_list'),
                                controller: _scrollController,
                                addAutomaticKeepAlives: false,
                                padding: EdgeInsets.only(
                                  top: _leadingPadding,
                                  bottom: _trailingPadding,
                                ),
                                itemExtentBuilder: (index, _) =>
                                    _itemExtents[index],
                                rowOffsets: _itemOffsets,
                                itemCount: _windowLength,
                                findChildIndexCallback: (key) {
                                  if (key is! ValueKey<int>) return null;
                                  final local = key.value - _windowStart;
                                  return local >= 0 && local < _windowLength
                                      ? local
                                      : null;
                                },
                                itemBuilder: (context, localIndex) {
                                  final index = _windowStart + localIndex;
                                  final cue = widget.cues[index];
                                  return _TimelineSubtitleRow(
                                    key: ValueKey<int>(index),
                                    index: index,
                                    text: cue.text,
                                    original: _secondaryText(cue),
                                    focusedIndexNotifier: _focusedIndexNotifier,
                                    isBrowsing: _isBrowsing,
                                    isLandscape: widget.isLandscape,
                                    textLeftInset: leftInset,
                                    textHorizontalPadding: rightInset,
                                    textVerticalPadding: _textVerticalPadding,
                                    focusedTextStyle: focusedTextStyle,
                                    unfocusedTextStyle: unfocusedTextStyle,
                                    onSeekFocused: _seekToFocusedSubtitle,
                                    onBrowseToIndex: _browseToIndex,
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_isBrowsing && widget.cues.isNotEmpty)
                    Builder(
                      builder: (context) {
                        const seekBarHeight = 44.0;
                        final seekBarTop = max(
                          0.0,
                          (_viewportHeight - seekBarHeight) / 2,
                        );
                        final timeTextStyle = Theme.of(context)
                            .textTheme
                            .labelSmall
                            ?.copyWith(
                              color: cs.primary,
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            );
                        final pillBackgroundColor = isDark
                            ? cs.surfaceContainerHighest.withValues(alpha: 0.92)
                            : cs.surfaceContainerHighest.withValues(
                                alpha: 0.96,
                              );
                        final pillBorderSide = BorderSide(
                          color: cs.primary.withValues(
                            alpha: isDark ? 0.35 : 0.25,
                          ),
                          width: 0.8,
                        );
                        final pillShadows = [
                          BoxShadow(
                            color: cs.shadow.withValues(
                              alpha: isDark ? 0.35 : 0.08,
                            ),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ];
                        final pillDecoration = BoxDecoration(
                          color: pillBackgroundColor,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.fromBorderSide(pillBorderSide),
                          boxShadow: pillShadows,
                        );
                        Widget buildCueTimeText() =>
                            ValueListenableBuilder<int>(
                              valueListenable: _focusedIndexNotifier,
                              builder: (context, focusedIndex, _) {
                                final safeIndex = focusedIndex.clamp(
                                  0,
                                  widget.cues.length - 1,
                                );
                                return Text(
                                  formatDurationCompact(
                                    widget.cues[safeIndex].start,
                                  ),
                                  style: timeTextStyle,
                                );
                              },
                            );
                        return Positioned(
                          left: widget.isLandscape ? 12 : 6,
                          right: widget.isLandscape
                              ? (narrowLandscape ? 8 : 12)
                              : 4,
                          top: seekBarTop,
                          height: seekBarHeight,
                          child: RepaintBoundary(
                            child: TweenAnimationBuilder<double>(
                              tween: Tween<double>(begin: 0.0, end: 1.0),
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 160),
                              curve: Curves.easeOutCubic,
                              builder: (context, opacity, child) =>
                                  opacity >= 0.999
                                  ? child!
                                  : Opacity(opacity: opacity, child: child),
                              child: Row(
                                children: [
                                  if (widget.isLandscape)
                                    const Spacer()
                                  else ...[
                                    IgnorePointer(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 3,
                                        ),
                                        decoration: pillDecoration,
                                        child: buildCueTimeText(),
                                      ),
                                    ),
                                    const SizedBox(width: 3),
                                  ],
                                  SizedBox(
                                    key: const ValueKey(
                                      'subtitle_timeline_seek_dashes',
                                    ),
                                    width: widget.isLandscape
                                        ? (narrowLandscape ? 10 : 36)
                                        : 8,
                                    child: IgnorePointer(
                                      child: CustomPaint(
                                        painter: _DashedLinePainter(
                                          color: cs.primary.withValues(
                                            alpha: isDark ? 0.6 : 0.45,
                                          ),
                                          fadeOutRight: !widget.isLandscape,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (!widget.isLandscape) const Spacer(),
                                  Tooltip(
                                    message: i18n.tr('seek_to_subtitle'),
                                    child: Semantics(
                                      button: true,
                                      label: i18n.tr('seek_to_subtitle'),
                                      child: GestureDetector(
                                        key: const ValueKey(
                                          'subtitle_timeline_seek_button',
                                        ),
                                        behavior: HitTestBehavior.opaque,
                                        onTap: _seekToFocusedSubtitle,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minWidth: 44,
                                            minHeight: 44,
                                          ),
                                          child: Center(
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                                boxShadow: pillShadows,
                                              ),
                                              child: Material(
                                                color: pillBackgroundColor,
                                                shape: StadiumBorder(
                                                  side: pillBorderSide,
                                                ),
                                                clipBehavior: Clip.antiAlias,
                                                child: AppEntryInkWell(
                                                  key: const ValueKey(
                                                    'subtitle_timeline_seek_pill',
                                                  ),
                                                  customBorder:
                                                      const StadiumBorder(),
                                                  onTap: _seekToFocusedSubtitle,
                                                  child: widget.isLandscape
                                                      ? SizedBox(
                                                          height: 32,
                                                          child: Padding(
                                                            padding:
                                                                EdgeInsets.only(
                                                                  left:
                                                                      narrowLandscape
                                                                      ? 8
                                                                      : 10,
                                                                  right: 4,
                                                                ),
                                                            child: Row(
                                                              mainAxisSize:
                                                                  MainAxisSize
                                                                      .min,
                                                              children: [
                                                                buildCueTimeText(),
                                                                SizedBox(
                                                                  width:
                                                                      narrowLandscape
                                                                      ? 4
                                                                      : 6,
                                                                ),
                                                                Container(
                                                                  width: 24,
                                                                  height: 24,
                                                                  decoration: BoxDecoration(
                                                                    shape: BoxShape
                                                                        .circle,
                                                                    color: cs
                                                                        .primary,
                                                                  ),
                                                                  child: Icon(
                                                                    Icons
                                                                        .play_arrow_rounded,
                                                                    color: cs
                                                                        .onPrimary,
                                                                    size: 16,
                                                                  ),
                                                                ),
                                                              ],
                                                            ),
                                                          ),
                                                        )
                                                      : SizedBox(
                                                          width: 32,
                                                          height: 32,
                                                          child: Padding(
                                                            padding:
                                                                const EdgeInsets.all(
                                                                  3,
                                                                ),
                                                            child: DecoratedBox(
                                                              decoration:
                                                                  BoxDecoration(
                                                                    shape: BoxShape
                                                                        .circle,
                                                                    color: cs
                                                                        .primary,
                                                                  ),
                                                              child: Icon(
                                                                Icons
                                                                    .play_arrow_rounded,
                                                                color: cs
                                                                    .onPrimary,
                                                                size: 17,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  if (defaultTargetPlatform == TargetPlatform.windows)
                    Positioned.fill(
                      child: Listener(
                        behavior: HitTestBehavior.translucent,
                        onPointerSignal: _handlePointerSignal,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

String? _secondaryText(SubtitleCue cue) {
  final value = cue.originalText?.trim();
  return value == null || value.isEmpty || value == cue.text.trim()
      ? null
      : value;
}

TextStyle _secondaryStyle(TextStyle style) => style.copyWith(
  fontSize: style.fontSize! - 1.5,
  color: style.color?.withValues(alpha: style.color!.a * 0.78),
);

class _TimelineSubtitleRow extends StatefulWidget {
  const _TimelineSubtitleRow({
    super.key,
    required this.index,
    required this.text,
    required this.focusedIndexNotifier,
    required this.isBrowsing,
    required this.isLandscape,
    required this.textLeftInset,
    required this.textHorizontalPadding,
    required this.original,
    required this.textVerticalPadding,
    required this.focusedTextStyle,
    required this.unfocusedTextStyle,
    required this.onSeekFocused,
    required this.onBrowseToIndex,
  });

  final int index;
  final String text;
  final ValueListenable<int> focusedIndexNotifier;
  final bool isBrowsing;
  final bool isLandscape;
  final double textLeftInset;
  final double textHorizontalPadding;
  final String? original;
  final double textVerticalPadding;
  final TextStyle focusedTextStyle;
  final TextStyle unfocusedTextStyle;
  final VoidCallback onSeekFocused;
  final ValueChanged<int> onBrowseToIndex;

  @override
  State<_TimelineSubtitleRow> createState() => _TimelineSubtitleRowState();
}

class _TimelineSubtitleRowState extends State<_TimelineSubtitleRow> {
  late bool _isFocused;
  bool _isHovered = false;

  @override
  void initState() {
    super.initState();
    _isFocused = widget.focusedIndexNotifier.value == widget.index;
    widget.focusedIndexNotifier.addListener(_handleFocusChanged);
  }

  @override
  void didUpdateWidget(covariant _TimelineSubtitleRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusedIndexNotifier != widget.focusedIndexNotifier) {
      oldWidget.focusedIndexNotifier.removeListener(_handleFocusChanged);
      widget.focusedIndexNotifier.addListener(_handleFocusChanged);
    }
    _isFocused = widget.focusedIndexNotifier.value == widget.index;
  }

  @override
  void dispose() {
    widget.focusedIndexNotifier.removeListener(_handleFocusChanged);
    super.dispose();
  }

  void _handleFocusChanged() {
    final nextFocused = widget.focusedIndexNotifier.value == widget.index;
    if (nextFocused != _isFocused && mounted) {
      setState(() => _isFocused = nextFocused);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isFocused = _isFocused;
    final canTapToSeek = isFocused && widget.isBrowsing;
    final scaleFocusedCue =
        isFocused && Theme.of(context).platform != TargetPlatform.android;
    final style = isFocused
        ? widget.focusedTextStyle
        : _isHovered
        ? widget.unfocusedTextStyle.copyWith(
            color: widget.focusedTextStyle.color,
          )
        : widget.unfocusedTextStyle;
    final align = widget.isLandscape ? TextAlign.left : TextAlign.center;
    return Semantics(
      selected: isFocused,
      button: !isFocused || canTapToSeek,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: isFocused && !canTapToSeek
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          borderRadius: AppRadius.borderSmall,
          hoverColor: Colors.transparent,
          onHover: (hovered) => setState(() => _isHovered = hovered),
          splashFactory: AppTapHighlightFactory.button,
          onTap: isFocused
              ? (canTapToSeek ? widget.onSeekFocused : null)
              : () => widget.onBrowseToIndex(widget.index),
          child: SizedBox(
            key: ValueKey('subtitle_timeline_cue_${widget.index}'),
            child: Padding(
              key: ValueKey('subtitle_timeline_text_padding_${widget.index}'),
              padding: EdgeInsets.fromLTRB(
                widget.textLeftInset,
                widget.textVerticalPadding,
                widget.textHorizontalPadding,
                widget.textVerticalPadding,
              ),
              child: Align(
                alignment: widget.isLandscape
                    ? Alignment.centerLeft
                    : Alignment.center,
                child: AnimatedScale(
                  alignment: widget.isLandscape
                      ? Alignment.centerLeft
                      : Alignment.center,
                  scale:
                      scaleFocusedCue &&
                          AppInteractionEffects.of(
                            context,
                          ).animateDecorativeScale
                      ? 1.03
                      : 1,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: kAppSpringCurve,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: widget.isLandscape
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      Text(
                        widget.text,
                        key: ValueKey('subtitle_timeline_text_${widget.index}'),
                        style: style,
                        textAlign: align,
                      ),
                      if (widget.original case final original?) ...[
                        const SizedBox(height: 4),
                        Text(
                          original,
                          style: _secondaryStyle(style),
                          textAlign: align,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

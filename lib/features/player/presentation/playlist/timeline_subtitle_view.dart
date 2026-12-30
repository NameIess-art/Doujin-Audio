import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/immutable_collections.dart';
import '../../../../core/media/subtitle_parser.dart';
import '../../../../core/media/time_text_formatters.dart';
import '../../../../core/widgets/app_buttons.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_glass_surface.dart';
import '../../../../core/widgets/app_search_page.dart';
import '../../../../core/widgets/app_tap_highlight.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/interaction_effects.dart';
import '../../../../core/widgets/scroll_activity_gate.dart';
import '../../../../core/widgets/scroll_to_top_list.dart';
import '../../../../core/widgets/search_highlight.dart';
import '../../../../core/widgets/top_page_header.dart';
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
    this.displayMode = SubtitleDisplayMode.bilingual,
    this.isRepeating,
    this.canRepeat,
    this.onRepeat,
    this.isLandscape = false,
    this.onInitialFrameReady,
  });

  final List<SubtitleCue> cues;
  final SubtitleDisplayMode displayMode;
  final bool Function(SubtitleCue)? isRepeating;
  final bool Function(SubtitleCue)? canRepeat;
  final ValueChanged<SubtitleCue>? onRepeat;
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
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  List<int>? _matches;
  String _query = '';
  List<SubtitleCue>? _searchCues;
  List<(String, String?)>? _normalizedCues;
  Timer? _searchTimer;
  LocalHistoryEntry? _searchHistory;

  void _openSearch() {
    _returnTimer?.cancel();
    _wheelTargetIndex = null;
    _isBrowsing = false;
    _searchCues ??= immutableList(widget.cues);
    _search('');
    if (_scrollController.hasClients &&
        _scrollController.position.isScrollingNotifier.value) {
      _scrollController.jumpTo(_scrollController.offset);
    }
    final route = ModalRoute.of(context);
    if (route != null) {
      _searchHistory = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          if (_searchHistory == null) return;
          _searchHistory = null;
          _closeSearch();
        },
      );
      route.addLocalHistoryEntry(_searchHistory!);
    }
    HardwareKeyboard.instance.addHandler(_handleSearchKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _matches != null) _searchFocusNode.requestFocus();
    });
  }

  bool _handleSearchKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !mounted ||
        _matches == null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    _closeSearch();
    return true;
  }

  void _detachSearch() {
    _searchTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleSearchKey);
    final history = _searchHistory;
    _searchHistory = null;
    history?.remove();
  }

  void _closeSearch({bool returnToPlayback = true}) {
    _detachSearch();
    _searchFocusNode.unfocus();
    _searchController.clear();
    setState(() {
      _matches = null;
      _query = '';
      if (returnToPlayback && widget.cues.isNotEmpty) {
        _focusedIndex = _currentPlaybackIndex.clamp(0, _lastIndex);
        if (!_windowContains(_focusedIndex)) _resetWindowAround(_focusedIndex);
        _scheduleLayoutAlignment();
      }
    });
  }

  void _search(String input) {
    _searchTimer?.cancel();
    final query = input.trim().toLowerCase();
    void apply() => setState(() => _updateMatches(query));
    if (query.isNotEmpty && widget.cues.length >= 500) {
      _searchTimer = Timer(const Duration(milliseconds: 150), apply);
    } else {
      apply();
    }
  }

  void _updateMatches(String query) {
    final previous = _matches;
    if (query.isEmpty) {
      _matches = List<int>.generate(
        widget.cues.length,
        (i) => i,
        growable: false,
      );
    } else {
      final normalized = _normalizedCues ??= [
        for (final cue in widget.cues)
          (cue.text.toLowerCase(), cue.originalText?.toLowerCase()),
      ];
      bool matches(int index) {
        final (text, original) = normalized[index];
        return text.contains(query) || (original?.contains(query) ?? false);
      }

      _matches =
          previous != null && _query.isNotEmpty && query.startsWith(_query)
          ? previous.where(matches).toList(growable: false)
          : [
              for (var i = 0; i < normalized.length; i++)
                if (matches(i)) i,
            ];
    }
    _query = query;
  }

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
    if (!mounted || _matches != null || widget.cues.isEmpty) return;
    final playbackIndex = _currentPlaybackIndex.clamp(0, _lastIndex);
    if (_isBrowsing || _isPointerDown) {
      if (_focusedIndex == playbackIndex) {
        _returnTimer?.cancel();
        if (_isBrowsing) setState(() => _isBrowsing = false);
      }
      return;
    }
    if (_focusedIndex == playbackIndex) return;
    _wheelTargetIndex = null;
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
    if (oldWidget.displayMode != widget.displayMode) {
      _layoutSignature = null;
      _measuredCueExtents.clear();
    }
    final cuesChanged =
        !identical(oldWidget.cues, widget.cues) ||
        (_searchCues != null && !listEquals(_searchCues, widget.cues));
    if (cuesChanged) {
      _searchTimer?.cancel();
      _normalizedCues = null;
      _searchCues = null;
      _query = '';
      if (_matches != null) {
        _searchCues = immutableList(widget.cues);
        _updateMatches(_searchController.text.trim().toLowerCase());
      }
    }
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
    if (cuesChanged) {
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
    if (_matches != null) return;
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
    if (_matches != null) _detachSearch();
    _returnTimer?.cancel();
    widget.playbackSubtitleIndexListenable?.removeListener(
      _handlePlaybackSubtitleIndexChanged,
    );
    _cachedEdgeFadeShader = null;
    _cachedEdgeFadeBounds = null;
    _cachedLandscape = null;
    _focusedIndexNotifier.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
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
      _wheelTargetIndex = null;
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
    if (_matches != null ||
        !_scrollController.hasClients ||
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
    if (_matches != null ||
        _isProgrammaticScroll ||
        _scrollController.isWheelScrolling) {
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
    if (_matches != null || widget.cues.isEmpty) return;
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
    void finishScroll() {
      if (_scrollAnimationGen == gen) _isProgrammaticScroll = false;
    }

    void moveImmediately(VoidCallback move) {
      _isProgrammaticScroll = true;
      try {
        move();
      } finally {
        finishScroll();
      }
    }

    if (fromWheel) {
      final delta = (_scrollController.offset - targetOffset).abs();
      moveImmediately(() => _scrollController.scrollWheelTo(targetOffset));
      if (delta < 0.05 || MediaQuery.disableAnimationsOf(context)) {
        _wheelTargetIndex = null;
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
      moveImmediately(() => _scrollController.jumpTo(targetOffset));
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
          .whenComplete(finishScroll),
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
    final (:primary, :original) = cue.displayLinesForMode(widget.displayMode);
    painter
      ..text = TextSpan(text: primary, style: textStyle)
      ..layout(maxWidth: textWidth);
    var height = painter.height;
    var width = painter.maxIntrinsicWidth;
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
    if (_matches != null || _layoutAlignmentScheduled) return;
    _layoutAlignmentScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _layoutAlignmentScheduled = false;
      if (!mounted ||
          _matches != null ||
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
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final highContrast =
        tokens.highContrast || MediaQuery.highContrastOf(context);
    final textLeftInset = widget.isLandscape
        ? landscapeDetailTextInset
        : _textHorizontalPadding;
    final baseTextStyle = theme.textTheme.bodyMedium ?? const TextStyle();
    final focusedTextStyle = baseTextStyle.copyWith(
      color: cs.primary,
      fontWeight: FontWeight.w700,
      fontSize: 16,
      height: 1.3,
    );
    final unfocusedColor = cs.onSurface.withValues(
      alpha: highContrast ? 0.78 : (isDark ? 0.68 : 0.66),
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

    if (widget.cues.isEmpty && _matches == null) {
      return Center(
        key: const ValueKey('subtitle_empty'),
        child: Text(i18n.tr('no_subtitle_for_track'), style: emptyTextStyle),
      );
    }

    final platform = Theme.of(context).platform;
    Widget repeatButton(SubtitleCue cue) {
      final active = widget.isRepeating?.call(cue) ?? false;
      return IconButton(
        tooltip: i18n.tr(
          active ? 'subtitle_repeat_stop' : 'subtitle_repeat_cue',
        ),
        isSelected: active,
        style: playbackIconColors(
          foregroundColor: active ? cs.primary : cs.onSurfaceVariant,
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
          backgroundColor: active ? cs.primaryContainer : null,
        ),
        icon: const Icon(Icons.repeat_one_rounded),
        onPressed: (widget.canRepeat?.call(cue) ?? cue.end > cue.start)
            ? () => widget.onRepeat!(cue)
            : null,
      );
    }

    Widget toolbar() => Positioned(
      top: 6,
      right: widget.isLandscape ? 0 : 6,
      child: HeaderActionPill(
        forceStandardButtons: true,
        children: [
          if (widget.onRepeat != null)
            ValueListenableBuilder<int>(
              valueListenable: _focusedIndexNotifier,
              builder: (_, index, _) => repeatButton(widget.cues[index]),
            ),
          IconButton(
            color: cs.onSurfaceVariant,
            tooltip: i18n.tr('subtitle_search'),
            icon: const Icon(Icons.search_rounded),
            onPressed: _openSearch,
          ),
        ],
      ),
    );

    Widget searchPanel(List<int> matches) {
      final theme = Theme.of(context);
      final terms = _query.isEmpty ? const <String>[] : [_query];
      Widget resultLine(String text, TextStyle? style) => SearchHighlightedText(
        text: text,
        terms: terms,
        style: style ?? const TextStyle(),
        maxLines: null,
        overflow: TextOverflow.clip,
      );
      final panelRadius = BorderRadius.only(
        topLeft: Radius.circular(tokens.radiusOverlay),
        topRight: Radius.circular(tokens.radiusOverlay),
        bottomLeft: Radius.circular(tokens.radiusSection),
        bottomRight: Radius.circular(tokens.radiusSection),
      );
      final primaryLineStyle = theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w600,
      );
      final secondaryLineStyle = theme.textTheme.bodySmall?.copyWith(
        color: cs.onSurfaceVariant,
      );
      final resultsList = matches.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Text(
                  i18n.tr('no_results_found'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : Theme(
              data: AppEntryInkWell.entryTheme(context),
              child: ListTileTheme.merge(
                minTileHeight: AppControlMetrics.modalTileMinHeight(platform),
                minVerticalPadding:
                    AppControlMetrics.modalTileMinVerticalPadding,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusCard,
                  ),
                ),
                child: ListView.builder(
                  key: ObjectKey(matches),
                  primary: false,
                  padding: const EdgeInsets.all(AppSpacing.xs),
                  itemCount: matches.length,
                  itemBuilder: (_, row) {
                    final index = matches[row];
                    final cue = widget.cues[index];
                    final visible = cue.displayLinesForMode(widget.displayMode);
                    final lines =
                        _query.isEmpty ||
                            visible.original != null ||
                            visible.primary.toLowerCase().contains(_query)
                        ? visible
                        : cue.displayLines;
                    final primary = resultLine(lines.primary, primaryLineStyle);
                    final original = lines.original;
                    return ListTile(
                      contentPadding: AppControlMetrics.modalTilePadding,
                      title: original == null
                          ? primary
                          : resultLine(original, secondaryLineStyle),
                      subtitle: original == null ? null : primary,
                      trailing: widget.onRepeat == null
                          ? null
                          : repeatButton(cue),
                      onTap: () {
                        _closeSearch(returnToPlayback: false);
                        _scrollToIndex(index, animate: false);
                        _seekToFocusedSubtitle();
                      },
                    );
                  },
                ).withWindowsSmoothScroll(),
              ),
            );
      final content = AppSolidSurfaceScope(
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(AppSpacing.xs),
                child: Row(
                  spacing: AppSpacing.xs,
                  children: [
                    Expanded(
                      child: AppSearchCapsule(
                        controller: _searchController,
                        focusNode: _searchFocusNode,
                        hintText: i18n.tr('subtitle_search'),
                        onChanged: _search,
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_searchController.text.isNotEmpty)
                              IconButton(
                                style: AppSearchCapsule.clearButtonStyle(
                                  context,
                                ),
                                tooltip: i18n.tr('clear'),
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () {
                                  _searchController.clear();
                                  _search('');
                                  _searchFocusNode.requestFocus();
                                },
                              ),
                            Padding(
                              padding: EdgeInsetsDirectional.only(
                                start: _searchController.text.isEmpty ? 8 : 0,
                                end: 12,
                              ),
                              child: Text(
                                '${matches.length}',
                                key: const ValueKey(
                                  'subtitle_search_match_count',
                                ),
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    HeaderFloatingButton(
                      child: IconButton(
                        key: const ValueKey('subtitle_search_close_button'),
                        tooltip: i18n.tr('close'),
                        icon: const Icon(Icons.close_rounded),
                        onPressed: _closeSearch,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                thickness: 1,
                color: appOverlayBorderColor(cs, tokens),
              ),
              Expanded(
                // Isolate and clip list ink features so partially scrolled
                // rows cannot paint hover/press highlights over the header.
                child: ClipRect(
                  child: Material(
                    type: MaterialType.transparency,
                    child: resultsList,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      final panel = SizedBox.expand(
        key: const ValueKey('subtitle_search_panel'),
        child: AppGlassSurface(
          enabled: tokens.barGlassEnabled,
          backgroundColor: cs.surfaceContainerHigh.withValues(
            alpha: tokens.barGlassEnabled ? 0.9 : 1.0,
          ),
          borderRadius: panelRadius,
          child: DecoratedBox(
            key: const ValueKey('subtitle_search_panel_surface'),
            decoration: BoxDecoration(
              borderRadius: panelRadius,
              border: Border.all(
                color: appOverlayBorderColor(cs, tokens, elevated: true),
              ),
            ),
            child: content,
          ),
        ),
      );
      final horizontalInset = widget.isLandscape
          ? 0.0
          : portraitDetailPanelInset;
      return Positioned.fill(
        left: horizontalInset,
        right: horizontalInset,
        child: platform == TargetPlatform.windows
            ? panel
            : ScrollConfiguration(
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(scrollbars: false),
                child: panel,
              ),
      );
    }

    Widget buildSeekBar(BuildContext context, bool narrowLandscape) {
      const seekBarHeight = 44.0;
      final seekBarTop = max(0.0, (_viewportHeight - seekBarHeight) / 2);
      final timeTextStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
        color: cs.primary,
        fontWeight: FontWeight.w700,
        fontSize: 11,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final tokens = AppDesignTokens.of(context);
      final pillBackgroundColor = tokens.pureBlack && isDark
          ? cs.surface
          : appFloatingSurfaceColor(cs).withValues(
              alpha: tokens.highContrast ? 1.0 : (isDark ? 0.94 : 0.96),
            );
      final pillBorderSide = BorderSide(
        color: tokens.highContrast || tokens.pureBlack
            ? appOverlayBorderColor(cs, tokens, elevated: true)
            : cs.primary.withValues(alpha: isDark ? 0.35 : 0.25),
        width: 0.8,
      );
      final pillShadows = [
        BoxShadow(
          color: cs.shadow.withValues(alpha: isDark ? 0.35 : 0.08),
          blurRadius: 8,
          offset: const Offset(0, 2),
        ),
      ];
      final pillDecoration = BoxDecoration(
        color: pillBackgroundColor,
        borderRadius: BorderRadius.circular(tokens.radiusCapsule),
        border: Border.fromBorderSide(pillBorderSide),
        boxShadow: pillShadows,
      );
      final seekLabel = i18n.tr('seek_to_subtitle');
      final cueTime = ValueListenableBuilder<int>(
        valueListenable: _focusedIndexNotifier,
        builder: (context, focusedIndex, _) {
          final safeIndex = focusedIndex.clamp(0, widget.cues.length - 1);
          return Text(
            formatDurationCompact(widget.cues[safeIndex].start),
            style: timeTextStyle,
          );
        },
      );
      return Positioned(
        left: widget.isLandscape ? 12 : 6,
        right: widget.isLandscape ? (narrowLandscape ? 8 : 12) : 4,
        top: seekBarTop,
        height: seekBarHeight,
        child: AppDeferredFade(
          visible: _isBrowsing && widget.cues.isNotEmpty,
          animateInitial: true,
          fadeInDuration: const Duration(milliseconds: 160),
          fadeOutDuration: const Duration(milliseconds: 140),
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
                    child: cueTime,
                  ),
                ),
                const SizedBox(width: 3),
              ],
              SizedBox(
                key: const ValueKey('subtitle_timeline_seek_dashes'),
                width: widget.isLandscape ? (narrowLandscape ? 10 : 36) : 8,
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _DashedLinePainter(
                      color: cs.primary.withValues(alpha: isDark ? 0.6 : 0.45),
                      fadeOutRight: !widget.isLandscape,
                    ),
                  ),
                ),
              ),
              if (!widget.isLandscape) const Spacer(),
              _TimelineSubtitleSeekButton(
                key: const ValueKey('subtitle_timeline_seek_button'),
                seekLabel: seekLabel,
                pillDecoration: pillDecoration,
                isLandscape: widget.isLandscape,
                narrowLandscape: narrowLandscape,
                cueTime: cueTime,
                onTap: _seekToFocusedSubtitle,
              ),
            ],
          ),
        ),
      );
    }

    if (widget.cues.isEmpty) {
      return Stack(children: [searchPanel(_matches!)]);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrowLandscape =
            widget.isLandscape && constraints.maxWidth < 400;
        // Keep horizontal text insets constant between auto-follow and browsing
        // so scrolling never rewraps or shifts multi-line subtitle rows.
        final leftInset = textLeftInset;
        const rightInset = _textHorizontalPadding;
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
        final timeline = SizedBox(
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
                                  final lines = widget.cues[index]
                                      .displayLinesForMode(widget.displayMode);
                                  return _TimelineSubtitleRow(
                                    key: ValueKey<int>(index),
                                    index: index,
                                    text: lines.primary,
                                    original: lines.original,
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
                  if (widget.cues.isNotEmpty)
                    Builder(
                      builder: (context) =>
                          buildSeekBar(context, narrowLandscape),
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
        return Stack(
          children: [
            IgnorePointer(
              ignoring: _matches != null,
              child: ExcludeSemantics(
                excluding: _matches != null,
                child: timeline,
              ),
            ),
            if (_matches case final matches?)
              searchPanel(matches)
            else
              toolbar(),
          ],
        );
      },
    );
  }
}

TextStyle _secondaryStyle(TextStyle style) => style.copyWith(
  fontSize: style.fontSize! - 2,
  color: style.color?.withValues(alpha: style.color!.a * 0.78),
);

class _TimelineSubtitleSeekButton extends StatefulWidget {
  const _TimelineSubtitleSeekButton({
    super.key,
    required this.seekLabel,
    required this.pillDecoration,
    required this.isLandscape,
    required this.narrowLandscape,
    required this.cueTime,
    required this.onTap,
  });

  final String seekLabel;
  final BoxDecoration pillDecoration;
  final bool isLandscape;
  final bool narrowLandscape;
  final Widget cueTime;
  final VoidCallback onTap;

  @override
  State<_TimelineSubtitleSeekButton> createState() =>
      _TimelineSubtitleSeekButtonState();
}

class _TimelineSubtitleSeekButtonState
    extends State<_TimelineSubtitleSeekButton> {
  final WidgetStatesController _statesController = WidgetStatesController();

  @override
  void dispose() {
    _statesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final animate =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    final duration = !animate || theme.platform == TargetPlatform.android
        ? Duration.zero
        : AppInteractionEffects.of(
            context,
          ).buttonDuration(AppButtonFeedbackKind.surface, pressed: false);
    final playButtonSize = widget.isLandscape ? 24.0 : 26.0;
    final playIcon = Icon(
      Icons.play_arrow_rounded,
      color: cs.onPrimary,
      size: widget.isLandscape ? 16 : 17,
    );
    final playButton = ValueListenableBuilder<Set<WidgetState>>(
      valueListenable: _statesController,
      child: playIcon,
      builder: (context, states, child) {
        final pressed = states.contains(WidgetState.pressed);
        final hovered = states.contains(WidgetState.hovered);
        final focused = isWindows && states.contains(WidgetState.focused);
        final fillColor = appSurfaceHighlight(
          cs,
          cs.primary,
          pressed: pressed,
          hovered: hovered,
        );
        final playCorner = AppDesignTokens.of(
          context,
        ).iconButtonRadiusFor(playButtonSize);
        return AnimatedContainer(
          key: const ValueKey('subtitle_timeline_seek_play_button'),
          duration: duration,
          width: playButtonSize,
          height: playButtonSize,
          decoration: BoxDecoration(
            shape: playCorner == null ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: playCorner == null
                ? null
                : BorderRadius.circular(playCorner),
            color: fillColor,
            border: focused ? Border.all(color: cs.onSurface, width: 2) : null,
          ),
          child: child,
        );
      },
    );

    return Tooltip(
      message: widget.seekLabel,
      child: Semantics(
        button: true,
        label: widget.seekLabel,
        child: FocusableActionDetector(
          onShowFocusHighlight: (focused) =>
              _statesController.update(WidgetState.focused, focused),
          shortcuts: const <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          },
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onTap();
                return null;
              },
            ),
          },
          child: AppButtonPointerRegion(
            statesController: _statesController,
            cursor: SystemMouseCursors.click,
            builder: (context, _) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: Center(
                  child: Container(
                    key: const ValueKey('subtitle_timeline_seek_pill'),
                    width: widget.isLandscape ? null : 32,
                    height: 32,
                    decoration: widget.pillDecoration,
                    child: widget.isLandscape
                        ? Padding(
                            padding: EdgeInsets.only(
                              left: widget.narrowLandscape ? 8 : 10,
                              right: 4,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                widget.cueTime,
                                SizedBox(width: widget.narrowLandscape ? 4 : 6),
                                playButton,
                              ],
                            ),
                          )
                        : Center(child: playButton),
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
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    // Measure and lay out at the largest size so focus never changes wrapping.
    final layoutStyle = widget.focusedTextStyle.copyWith(
      color: isFocused || _isHovered
          ? widget.focusedTextStyle.color
          : widget.unfocusedTextStyle.color,
    );
    final align = widget.isLandscape ? TextAlign.start : TextAlign.center;
    final alignment = widget.isLandscape
        ? AlignmentDirectional.centerStart.resolve(Directionality.of(context))
        : Alignment.center;
    final styleDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 150);
    final textColumn = AnimatedScale(
      scale: isFocused
          ? 1.0
          : widget.unfocusedTextStyle.fontSize! / layoutStyle.fontSize!,
      alignment: alignment,
      duration: styleDuration,
      curve: Curves.easeOutCubic,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: widget.isLandscape
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          if (widget.original case final original?) ...[
            AnimatedDefaultTextStyle(
              duration: styleDuration,
              curve: Curves.easeOutCubic,
              style: _secondaryStyle(layoutStyle),
              textAlign: align,
              child: Text(original, textAlign: align),
            ),
            const SizedBox(height: 4),
          ],
          AnimatedDefaultTextStyle(
            duration: styleDuration,
            curve: Curves.easeOutCubic,
            style: layoutStyle,
            textAlign: align,
            child: Text(
              widget.text,
              key: ValueKey('subtitle_timeline_text_${widget.index}'),
              textAlign: align,
            ),
          ),
        ],
      ),
    );
    return Semantics(
      selected: isFocused,
      button: !isFocused || canTapToSeek,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: isFocused && !canTapToSeek
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          borderRadius: BorderRadius.circular(
            AppDesignTokens.of(context).radiusSmall,
          ),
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
              child: Align(alignment: alignment, child: textColumn),
            ),
          ),
        ),
      ),
    );
  }
}

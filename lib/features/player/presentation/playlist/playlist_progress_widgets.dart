import 'audio_waveform_track.dart';
import '../../../../core/ui/color_contrast.dart';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/media/time_segment_label.dart';
import '../../../../core/media/time_text_formatters.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/interaction_effects.dart';
import '../../../../core/widgets/moving_follower.dart';
import '../../application/playback_facade.dart';
import '../../application/playback_session_snapshot.dart';
import '../playback_position_ui_gate.dart';
import '../playback_providers.dart';
import 'playlist_volume_timer_widgets.dart';
import 'segment_hit_index.dart';
import 'session_detail_theme.dart';

typedef _ProgressSliderValue = ({
  double maxMillis,
  double sliderValue,
  double bufferedValue,
  Duration duration,
  bool hasKnownDuration,
  bool canSeek,
});

typedef _ProgressTimecodeValue = ({int elapsedSeconds, int? durationSeconds});

extension on _ProgressTimecodeValue {
  String get elapsedText =>
      formatDurationCompact(Duration(seconds: elapsedSeconds));

  String get remainingText {
    final duration = durationSeconds;
    return duration == null
        ? '--:--'
        : '-${formatDurationCompact(Duration(seconds: duration - elapsedSeconds))}';
  }

  String get widthText {
    final duration = durationSeconds;
    return duration == null
        ? '00:00:00'
        : formatDurationCompact(Duration(seconds: duration));
  }
}

double _progressTrackWidth(double sliderWidth) =>
    max(1.0, sliderWidth - 2 * sessionDetailProgressTrackInset);

class SessionProgressBar extends StatelessWidget {
  const SessionProgressBar({
    super.key,
    required this.session,
    required this.playback,
    this.inlineTimecodes = false,
    this.tooltipOnly = false,
    this.trailingTimecodes = false,
    this.floating = false,
    this.compactSeekTarget = false,
    this.timeSegmentLabels = const <TimeSegmentLabel>[],
    this.selectedSegmentId,
    this.onSeekStart,
    this.onSeekCancel,
    this.onManualSeek,
  });

  static final Set<_ProgressSliderFrameState> _mountedFrames =
      <_ProgressSliderFrameState>{};

  static double get _compactSeekTargetHeight =>
      defaultTargetPlatform == TargetPlatform.android ? 28.0 : 24.0;

  static double get _defaultSeekTargetHeight =>
      defaultTargetPlatform == TargetPlatform.android
      ? kMinInteractiveDimension
      : _compactSeekTargetHeight;

  static double _resolveSeekTargetHeight(
    BuildContext context, {
    required bool compactSeekTarget,
    required bool hasTimeSegments,
    bool? hasWaveform,
  }) {
    final baseHeight = compactSeekTarget
        ? _compactSeekTargetHeight
        : _defaultSeekTargetHeight;
    final waveform =
        hasWaveform ?? SliderTheme.of(context).trackShape is AudioWaveformTrack;
    if (waveform) {
      return max(hasTimeSegments ? 56.0 : 32.0, baseHeight);
    }
    return baseHeight;
  }

  static double preferredHeight(
    BuildContext context, {
    bool inlineTimecodes = false,
    bool compactSeekTarget = false,
    bool hasTimeSegments = false,
    bool? hasWaveform,
  }) {
    final timecodeHeight = MediaQuery.textScalerOf(context).scale(13) * 1.1;
    final seekTargetHeight = _resolveSeekTargetHeight(
      context,
      compactSeekTarget: compactSeekTarget,
      hasTimeSegments: hasTimeSegments,
      hasWaveform: hasWaveform,
    );
    return inlineTimecodes
        ? max(seekTargetHeight, timecodeHeight)
        : seekTargetHeight + max(20.0, timecodeHeight);
  }

  static bool get isInteracting => _mountedFrames.any(
    (frame) => frame._sliderDragging || frame._pointerDown,
  );

  static bool isInProgressOrBottomControlsZone(Offset globalPosition) {
    for (final frame in _mountedFrames) {
      if (!frame.mounted) continue;
      final box =
          frame.widget.sliderKey.currentContext?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      if (globalPosition.dy >= topLeft.dy - 16) {
        return true;
      }
    }
    return false;
  }

  final PlaybackSessionSnapshot session;
  final PlaybackFacade playback;
  final bool floating;
  final bool inlineTimecodes;
  final bool tooltipOnly;
  final bool trailingTimecodes;
  final bool compactSeekTarget;
  final List<TimeSegmentLabel> timeSegmentLabels;
  final String? selectedSegmentId;
  final VoidCallback? onSeekStart;
  final VoidCallback? onSeekCancel;
  final ValueChanged<Duration>? onManualSeek;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final primaryColor = cs.primary;
    final staticLayer = _ProgressBarStaticLayer(
      session: session,
      labels: timeSegmentLabels,
      selectedSegmentId: selectedSegmentId,
      colorScheme: cs,
    );
    return _ProgressSliderAndTimecodes(
      session: session,
      playback: playback,
      primaryColor: primaryColor,
      staticLayer: staticLayer,
      timeSegmentLabels: timeSegmentLabels,
      selectedSegmentId: selectedSegmentId,
      onSeekStart: onSeekStart,
      onSeekCancel: onSeekCancel,
      onManualSeek: onManualSeek,
      floating: floating,
      inlineTimecodes: inlineTimecodes,
      tooltipOnly: tooltipOnly,
      trailingTimecodes: trailingTimecodes,
      seekTargetHeight: _resolveSeekTargetHeight(
        context,
        compactSeekTarget: compactSeekTarget,
        hasTimeSegments: timeSegmentLabels.isNotEmpty,
      ),
    );
  }
}

class _ProgressSliderAndTimecodes extends ConsumerStatefulWidget {
  const _ProgressSliderAndTimecodes({
    required this.session,
    required this.playback,
    required this.primaryColor,
    required this.staticLayer,
    required this.timeSegmentLabels,
    required this.selectedSegmentId,
    required this.onSeekStart,
    required this.onSeekCancel,
    required this.onManualSeek,
    required this.floating,
    required this.inlineTimecodes,
    required this.tooltipOnly,
    required this.trailingTimecodes,
    required this.seekTargetHeight,
  });

  final PlaybackSessionSnapshot session;
  final PlaybackFacade playback;
  final Color primaryColor;
  final Widget staticLayer;
  final List<TimeSegmentLabel> timeSegmentLabels;
  final String? selectedSegmentId;
  final VoidCallback? onSeekStart;
  final VoidCallback? onSeekCancel;
  final ValueChanged<Duration>? onManualSeek;
  final bool floating;
  final bool inlineTimecodes;
  final bool tooltipOnly;
  final bool trailingTimecodes;
  final double seekTargetHeight;

  @override
  ConsumerState<_ProgressSliderAndTimecodes> createState() =>
      _ProgressSliderAndTimecodesState();
}

class _ProgressSliderAndTimecodesState
    extends ConsumerState<_ProgressSliderAndTimecodes> {
  late final PlaybackPositionUiGate _positionGate;
  late final ValueNotifier<_ProgressSliderValue> _sliderValue;
  late final ValueNotifier<_ProgressTimecodeValue> _timecodeValue;
  late final ValueNotifier<_ProgressTooltipState?> _tooltipValue;
  bool _isDragging = false;
  double? _dragValueMs;
  double? _hoverValueMs;
  double? _optimisticSeekMs;
  final Stopwatch _optimisticSeekClock = Stopwatch();
  bool _tickerModeEnabled = true;
  double _devicePixelRatio = 1.0;
  final _sliderKey = GlobalKey();
  RenderBox? _cachedSliderBox;
  SegmentHitIndex? _segmentIndex;
  int? _formattedSecond;
  String? _formattedTime;

  String _hoverTime(Duration position) {
    if (_formattedSecond != position.inSeconds) {
      _formattedSecond = position.inSeconds;
      _formattedTime = formatDurationCompact(position);
    }
    return _formattedTime!;
  }

  double get _sliderWidth {
    var box = _cachedSliderBox;
    if (box == null || !box.attached) {
      box = _sliderKey.currentContext?.findRenderObject() as RenderBox?;
      _cachedSliderBox = box;
    }
    return box != null && box.attached && box.hasSize ? box.size.width : 0;
  }

  final _frameKey = GlobalKey<_ProgressSliderFrameState>();

  bool get _animatePosition => defaultTargetPlatform == TargetPlatform.android;

  PlaybackSessionSnapshot get _positionSession => _animatePosition
      ? widget.playback.sessionSnapshotById(widget.session.id) ?? widget.session
      : widget.session;

  @override
  void initState() {
    super.initState();
    _positionGate = PlaybackPositionUiGate(
      session: _positionSession,
      minUpdateInterval: const Duration(milliseconds: 16),
      alignToFrame: true,
      animatePosition: _animatePosition,
      animationStepResolution: 1000,
      maxAnimationInterval: const Duration(seconds: 1),
    )..addListener(_handlePositionTick);
    _sliderValue = ValueNotifier<_ProgressSliderValue>(
      _buildSliderValue(_positionGate.value),
    );
    _timecodeValue = ValueNotifier<_ProgressTimecodeValue>(
      _buildTimecodeValue(_sliderValue.value),
    );
    _tooltipValue = ValueNotifier<_ProgressTooltipState?>(null);
  }

  void _cancelActiveDrag() {
    final wasDragging = _isDragging || _dragValueMs != null;
    _isDragging = false;
    _dragValueMs = null;
    _hoverValueMs = null;
    _optimisticSeekMs = null;
    _optimisticSeekClock.stop();
    _clearTooltip();
    _frameKey.currentState?.cancelDrag();
    if (wasDragging) {
      _positionGate.tickerModeEnabled = _tickerModeEnabled;
      widget.onSeekCancel?.call();
      _publishProgressValue(force: true);
    }
  }

  @override
  void didUpdateWidget(covariant _ProgressSliderAndTimecodes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.timeSegmentLabels, widget.timeSegmentLabels)) {
      _segmentIndex = null;
      _clearTooltip();
    } else if (oldWidget.selectedSegmentId != widget.selectedSegmentId) {
      _clearTooltip();
    }
    if (oldWidget.session != widget.session) {
      final sessionChanged =
          oldWidget.session.id != widget.session.id ||
          oldWidget.session.currentTrackPath != widget.session.currentTrackPath;
      _positionGate.updateSession(_positionSession);
      final nextCanSeek = _buildSliderValue(_positionGate.value).canSeek;
      final shouldCancelDrag = sessionChanged || (_isDragging && !nextCanSeek);
      if (shouldCancelDrag) {
        _cancelActiveDrag();
      }
      _publishProgressValue(force: sessionChanged || shouldCancelDrag);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _devicePixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    _positionGate.positionAnimationEnabled = !MediaQuery.disableAnimationsOf(
      context,
    );
    final nextTickerMode = TickerMode.valuesOf(context).enabled;
    if (_tickerModeEnabled == nextTickerMode) return;
    _tickerModeEnabled = nextTickerMode;
    if (!_isDragging) {
      _positionGate.tickerModeEnabled = nextTickerMode;
    }
  }

  @override
  void dispose() {
    if (_isDragging || _dragValueMs != null) {
      _isDragging = false;
      _dragValueMs = null;
      final onSeekCancel = widget.onSeekCancel;
      if (onSeekCancel != null) {
        SchedulerBinding.instance.addPostFrameCallback((_) => onSeekCancel());
      }
    }
    _positionGate
      ..removeListener(_handlePositionTick)
      ..dispose();
    _sliderValue.dispose();
    _timecodeValue.dispose();
    _tooltipValue.dispose();
    super.dispose();
  }

  void _handlePositionTick() {
    if (_isDragging) return;
    _publishProgressValue();
  }

  @override
  Widget build(BuildContext context) {
    if (_animatePosition) {
      // The detail page retains its structural snapshot during transport changes.
      ref.listen(playbackSessionProvider(widget.session.id), (_, session) {
        if (session != null) _positionGate.updateSession(session);
      });
    }
    return RepaintBoundary(
      child: _ProgressSliderFrame(
        key: _frameKey,
        sliderValue: _sliderValue,
        timecodeValue: _timecodeValue,
        tooltipValue: _tooltipValue,
        staticLayer: widget.staticLayer,
        primaryColor: widget.primaryColor,
        onHover: _handleSliderHover,
        onHoverExit: _handleSliderHoverExit,
        onChangeStart: _handleSliderChangeStart,
        onChanged: _handleSliderChanged,
        onChangeEnd: _handleSliderChangeEnd,
        onChangeCancel: _cancelActiveDrag,
        floating: widget.floating,
        inlineTimecodes: widget.inlineTimecodes,
        tooltipOnly: widget.tooltipOnly,
        trailingTimecodes: widget.trailingTimecodes,
        seekTargetHeight: widget.seekTargetHeight,
        sliderKey: _sliderKey,
      ),
    );
  }

  void _publishProgressValue({bool force = false}) {
    final nextSlider = _buildSliderValue(_positionGate.value);
    if (force || _shouldUpdateSliderValue(_sliderValue.value, nextSlider)) {
      _sliderValue.value = nextSlider;
    }
    _timecodeValue.value = _buildTimecodeValue(nextSlider);
  }

  bool _shouldUpdateSliderValue(
    _ProgressSliderValue current,
    _ProgressSliderValue next,
  ) {
    if (_isDragging ||
        current.maxMillis != next.maxMillis ||
        current.bufferedValue != next.bufferedValue ||
        current.duration != next.duration ||
        current.hasKnownDuration != next.hasKnownDuration ||
        current.canSeek != next.canSeek) {
      return current != next;
    }
    if (current.sliderValue == next.sliderValue) return false;
    if (next.sliderValue <= 0 || next.sliderValue >= next.maxMillis) {
      return true;
    }
    final width = _sliderWidth;
    if (width <= 0 || next.maxMillis <= 0) return true;
    final physicalWidth = _progressTrackWidth(width) * _devicePixelRatio;
    if (_animatePosition && physicalWidth > 0) {
      _positionGate.animationStepResolution = physicalWidth.ceil();
    }
    final physicalPixelsDelta =
        ((next.sliderValue - current.sliderValue).abs() / next.maxMillis) *
        physicalWidth;
    return physicalPixelsDelta >= 1.0;
  }

  _ProgressSliderValue _buildSliderValue(PlaybackPositionUiSnapshot snapshot) {
    final duration = snapshot.duration;
    final bufferedPosition = snapshot.bufferedPosition;
    final hasKnownDuration = duration != null;
    final effectiveDuration = duration ?? Duration.zero;
    var position = _positionGate.displayPosition;
    if (hasKnownDuration && position > effectiveDuration) {
      position = effectiveDuration;
    }
    final durationMs = hasKnownDuration
        ? max(1, effectiveDuration.inMilliseconds)
        : max(1, max(position.inMilliseconds, bufferedPosition.inMilliseconds));
    final maxMillis = durationMs.toDouble();
    final rawPositionMs = position.inMilliseconds
        .clamp(0, durationMs)
        .toDouble();
    var basePositionMs = rawPositionMs;
    final heldSeek = _optimisticSeekMs;
    if (!_isDragging && heldSeek != null) {
      if ((rawPositionMs - heldSeek).abs() <= 500 ||
          _optimisticSeekClock.elapsedMilliseconds >= 240) {
        _optimisticSeekMs = null;
        _optimisticSeekClock.stop();
      } else {
        basePositionMs = heldSeek.clamp(0.0, maxMillis);
      }
    }
    final sliderValue =
        (_isDragging ? (_dragValueMs ?? basePositionMs) : basePositionMs).clamp(
          0.0,
          maxMillis,
        );
    final bufferedValue =
        (_isDragging
                ? max(bufferedPosition.inMilliseconds, sliderValue.round())
                : bufferedPosition.inMilliseconds)
            .clamp(0, durationMs)
            .toDouble();
    return (
      maxMillis: maxMillis,
      sliderValue: sliderValue,
      bufferedValue: bufferedValue,
      duration: effectiveDuration,
      hasKnownDuration: hasKnownDuration,
      canSeek: hasKnownDuration && effectiveDuration.inMilliseconds > 0,
    );
  }

  _ProgressTimecodeValue _buildTimecodeValue(
    _ProgressSliderValue value, {
    double? overridePositionMs,
  }) {
    final elapsed = (overridePositionMs ?? value.sliderValue).round() ~/ 1000;
    final duration = value.hasKnownDuration ? value.duration.inSeconds : null;
    return (
      elapsedSeconds: duration == null ? elapsed : elapsed.clamp(0, duration),
      durationSeconds: duration,
    );
  }

  void _handleSliderHover(Offset localPosition) {
    if (_isDragging) return;
    final hoverMs = _sliderValueAt(localPosition);
    if (hoverMs == null) return;
    _hoverValueMs = hoverMs;
    _showLabelsAtSliderValue(hoverMs, isHover: true);
  }

  void _handleSliderHoverExit() {
    if (_isDragging) return;
    if (_hoverValueMs == null) return;
    _hoverValueMs = null;
    _clearTooltip();
  }

  double? _sliderValueAt(Offset localPosition) {
    final value = _sliderValue.value;
    if (!value.canSeek) return null;
    final width = _sliderWidth;
    if (width <= 0) return null;
    final fraction =
        (localPosition.dx - sessionDetailProgressTrackInset) /
        _progressTrackWidth(width);
    return value.maxMillis * fraction.clamp(0.0, 1.0);
  }

  void _handleSliderChangeStart(double value) {
    widget.onSeekStart?.call();
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    _positionGate.tickerModeEnabled = false;
    _isDragging = true;
    _dragValueMs = value;
    _hoverValueMs = null;
    _optimisticSeekMs = null;
    _optimisticSeekClock.stop();
    _publishProgressValue();
    _showLabelsAtSliderValue(value);
  }

  void _handleSliderChanged(double value) {
    _isDragging = true;
    _dragValueMs = value;
    _hoverValueMs = null;
    _publishProgressValue();
    _showLabelsAtSliderValue(value);
  }

  void _handleSliderChangeEnd(double value) {
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    final position = Duration(milliseconds: value.round());
    widget.onManualSeek?.call(position);
    widget.playback.seekSession(widget.session.id, position);
    final committedPosition = widget.playback
        .sessionById(widget.session.id)
        ?.position;
    if (committedPosition != null) {
      _positionGate.syncPosition(committedPosition);
    }
    _optimisticSeekMs = value;
    _optimisticSeekClock
      ..reset()
      ..start();
    _isDragging = false;
    _dragValueMs = null;
    _hoverValueMs = null;
    _clearTooltip();
    _publishProgressValue(force: true);
    _positionGate.tickerModeEnabled = _tickerModeEnabled;
  }

  void _showLabelsAtSliderValue(double valueMs, {bool isHover = false}) {
    final labels = _overlayLabels;
    final showTime = isHover || widget.tooltipOnly || widget.trailingTimecodes;
    if (labels.isEmpty && !showTime) {
      _clearTooltip();
      return;
    }
    final slider = _sliderValue.value;
    final state = _tooltipStateForSliderValue(
      valueMs,
      slider.maxMillis,
      labels,
      showHoverTime: showTime,
    );
    _showLabelsAtPosition(state);
  }

  List<TimeSegmentLabel> get _overlayLabels =>
      _sliderValue.value.hasKnownDuration
      ? widget.timeSegmentLabels
      : const <TimeSegmentLabel>[];

  _ProgressTooltipState? _tooltipStateForSliderValue(
    double valueMs,
    double maxMillis,
    List<TimeSegmentLabel> labels, {
    bool showHoverTime = false,
  }) {
    if (labels.isEmpty && !showHoverTime) return null;
    final width = _sliderWidth;
    if (width <= 0) return null;
    final trackWidth = _progressTrackWidth(width);
    final ratio = (valueMs / maxMillis).clamp(0.0, 1.0);
    final dx = sessionDetailProgressTrackInset + trackWidth * ratio;
    final position = Duration(milliseconds: valueMs.round());
    return _tooltipStateForPosition(
      position,
      dx,
      width,
      labels,
      hoverTimeText: showHoverTime ? _hoverTime(position) : null,
    );
  }

  void _showLabelsAtPosition(_ProgressTooltipState? state) {
    final previous = _tooltipValue.value;
    if (previous == state) return;
    if (_isDragging && !listEquals(previous?.labels, state?.labels)) {
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    }
    _tooltipValue.value = state;
  }

  _ProgressTooltipState? _tooltipStateForPosition(
    Duration position,
    double dx,
    double width,
    List<TimeSegmentLabel> labels, {
    String? hoverTimeText,
  }) {
    final hits = labels.isEmpty
        ? const <TimeSegmentLabel>[]
        : (_segmentIndex ??= SegmentHitIndex(labels)).at(position);
    if (hits.isEmpty && hoverTimeText == null) return null;
    final halfWidth = hits.isEmpty ? 32.0 : 96.0;
    return _ProgressTooltipState(
      labels: hits,
      hoverTimeText: hoverTimeText,
      left: (dx - halfWidth).clamp(0.0, max(0.0, width - halfWidth * 2)),
    );
  }

  void _clearTooltip() {
    if (_tooltipValue.value == null) return;
    _tooltipValue.value = null;
  }
}

class _ProgressSliderFrame extends StatefulWidget {
  const _ProgressSliderFrame({
    super.key,
    required this.sliderValue,
    required this.timecodeValue,
    required this.tooltipValue,
    required this.staticLayer,
    required this.primaryColor,
    required this.onHover,
    required this.onHoverExit,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onChangeCancel,
    required this.floating,
    required this.inlineTimecodes,
    required this.tooltipOnly,
    required this.trailingTimecodes,
    required this.seekTargetHeight,
    required this.sliderKey,
  });

  final ValueListenable<_ProgressSliderValue> sliderValue;
  final ValueListenable<_ProgressTimecodeValue> timecodeValue;
  final ValueListenable<_ProgressTooltipState?> tooltipValue;
  final Widget staticLayer;
  final Color primaryColor;
  final ValueChanged<Offset> onHover;
  final VoidCallback onHoverExit;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final VoidCallback onChangeCancel;
  final bool floating;
  final bool inlineTimecodes;
  final bool tooltipOnly;
  final bool trailingTimecodes;
  final double seekTargetHeight;
  final GlobalKey sliderKey;

  @override
  State<_ProgressSliderFrame> createState() => _ProgressSliderFrameState();
}

class _ProgressSliderFrameState extends State<_ProgressSliderFrame>
    with SingleTickerProviderStateMixin {
  final OverlayPortalController _tooltipPortalController =
      OverlayPortalController();
  final LayerLink _layerLink = LayerLink();
  late final AnimationController _tooltipAnimation;
  late final CurvedAnimation _tooltipOpacity;
  final _tooltipContent = ValueNotifier<_ProgressTooltipState?>(null);
  final _tooltipLeft = ValueNotifier<double>(0);
  bool _tooltipVisible = false;
  bool _disableAnimations = false;
  bool _sliderHovered = false;
  bool _sliderDragging = false;
  bool _pointerDown = false;
  int? _scrubPointer;
  bool _ignoreCancelledEnd = false;
  double _scrubScale = 1.0;
  bool _usedFineScrub = false;
  double? _lastPointerLocalX;
  double? _fineValueMs;

  void _setSliderHovered(bool hovered) {
    if (_sliderHovered == hovered) return;
    setState(() => _sliderHovered = hovered);
  }

  void _setSliderDragging(bool dragging) {
    if (_sliderDragging == dragging) return;
    setState(() => _sliderDragging = dragging);
  }

  void _setPointerDown(bool down) {
    if (_pointerDown == down) return;
    _pointerDown = down;
    if (mounted) setState(() {});
  }

  void cancelDrag() {
    final wasDragging = _sliderDragging || _pointerDown;
    if (_sliderDragging) _ignoreCancelledEnd = true;
    _resetFineScrub();
    _scrubPointer = null;
    _pointerDown = false;
    if (wasDragging && mounted) {
      setState(() => _sliderDragging = false);
    } else {
      _sliderDragging = false;
    }
  }

  double? _currentTrackWidth() {
    final box =
        widget.sliderKey.currentContext?.findRenderObject() as RenderBox?;
    final width = box?.size.width ?? 0;
    if (width <= 0) return null;
    return _progressTrackWidth(width);
  }

  double _scrubScaleForOffset(Offset localPosition) {
    final verticalDistance = (localPosition.dy - widget.seekTargetHeight / 2)
        .abs();
    if (verticalDistance >= 96.0) return 0.25;
    if (verticalDistance >= 48.0) return 0.5;
    return 1.0;
  }

  void _handlePointerMoveScrub(PointerMoveEvent event) {
    final localPosition = event.localPosition;
    final prevX = _lastPointerLocalX;
    _lastPointerLocalX = localPosition.dx;
    if (!_sliderDragging) {
      _scrubScale = _scrubScaleForOffset(localPosition);
      return;
    }
    final nextScale = _scrubScaleForOffset(localPosition);
    if (nextScale != _scrubScale) {
      setState(() {
        _scrubScale = nextScale;
        if (nextScale < 1.0) {
          _usedFineScrub = true;
        }
      });
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    }
    if (!_usedFineScrub) return;
    final value = widget.sliderValue.value;
    if (!value.canSeek || value.maxMillis <= 0) return;
    final trackWidth = _currentTrackWidth();
    if (trackWidth == null || trackWidth <= 0) return;
    final dx = prevX == null ? event.delta.dx : (localPosition.dx - prevX);
    if (dx == 0) return;
    final currentMs = _fineValueMs ?? value.sliderValue;
    final rawDeltaMs = (dx / trackWidth) * value.maxMillis;
    double nextFine;
    if (_scrubScale < 1.0) {
      nextFine = (currentMs + rawDeltaMs * _scrubScale).clamp(
        0.0,
        value.maxMillis,
      );
    } else {
      final prevFingerMs = prevX == null
          ? ((localPosition.dx - dx - sessionDetailProgressTrackInset) /
                    trackWidth) *
                value.maxMillis
          : ((prevX - sessionDetailProgressTrackInset) / trackWidth) *
                value.maxMillis;
      final nextFingerMs =
          ((localPosition.dx - sessionDetailProgressTrackInset) / trackWidth) *
          value.maxMillis;
      var scale = 1.0;
      if (dx > 0 && prevFingerMs >= 0 && prevFingerMs < value.maxMillis - 1.0) {
        final remFinger = value.maxMillis - prevFingerMs;
        final remThumb = value.maxMillis - currentMs;
        scale = (remThumb / remFinger).clamp(0.25, 3.0);
      } else if (dx < 0 &&
          prevFingerMs > 1.0 &&
          prevFingerMs <= value.maxMillis) {
        final remFinger = prevFingerMs;
        final remThumb = currentMs;
        scale = (remThumb / remFinger).clamp(0.25, 3.0);
      }
      nextFine = (currentMs + rawDeltaMs * scale).clamp(0.0, value.maxMillis);
      final clampedFingerMs = nextFingerMs.clamp(0.0, value.maxMillis);
      if ((nextFine - clampedFingerMs).abs() <= 1.0) {
        nextFine = clampedFingerMs;
        _usedFineScrub = false;
      }
    }
    _fineValueMs = nextFine;
    widget.onChanged(nextFine);
  }

  void _resetFineScrub() {
    _scrubScale = 1.0;
    _usedFineScrub = false;
    _lastPointerLocalX = null;
    _fineValueMs = null;
  }

  @override
  void initState() {
    super.initState();
    SessionProgressBar._mountedFrames.add(this);
    _tooltipAnimation =
        AnimationController(vsync: this, duration: kAppFadeDuration)
          ..addStatusListener((status) {
            if (status == AnimationStatus.dismissed && !_tooltipVisible) {
              _setTooltipPortalVisible(false);
            }
          });
    _tooltipOpacity = CurvedAnimation(
      parent: _tooltipAnimation,
      curve: kAppSpringCurve,
      reverseCurve: Curves.easeInCubic,
    );
    widget.tooltipValue.addListener(_handleTooltipChanged);
    _syncTooltipState();
  }

  @override
  void didUpdateWidget(covariant _ProgressSliderFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tooltipValue != widget.tooltipValue) {
      oldWidget.tooltipValue.removeListener(_handleTooltipChanged);
      widget.tooltipValue.addListener(_handleTooltipChanged);
      _syncTooltipState();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    _tooltipAnimation.duration = _disableAnimations
        ? Duration.zero
        : kAppFadeDuration;
    if (!TickerMode.valuesOf(context).enabled) {
      _tooltipVisible = false;
      _tooltipAnimation.value = 0;
      _setTooltipPortalVisible(false);
    } else if (_disableAnimations) {
      _tooltipAnimation.value = _tooltipVisible ? 1 : 0;
    }
  }

  @override
  void dispose() {
    SessionProgressBar._mountedFrames.remove(this);
    widget.tooltipValue.removeListener(_handleTooltipChanged);
    _tooltipContent.dispose();
    _tooltipLeft.dispose();
    _tooltipOpacity.dispose();
    _tooltipAnimation.dispose();
    super.dispose();
  }

  void _handleTooltipChanged() {
    _syncTooltipState();
  }

  void _setTooltipPortalVisible(bool visible) {
    void update() {
      if (!mounted || visible != _tooltipVisible) return;
      if (visible) {
        _tooltipPortalController.show();
      } else {
        _tooltipPortalController.hide();
      }
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => update());
    } else {
      update();
    }
  }

  void _syncTooltipState() {
    final state = widget.tooltipValue.value;
    final shouldShow =
        state != null &&
        (state.labels.isNotEmpty || state.hoverTimeText != null);
    if (shouldShow) {
      _tooltipLeft.value = state.left;
      final content = _tooltipContent.value;
      if (content == null ||
          content.hoverTimeText != state.hoverTimeText ||
          !listEquals(content.labels, state.labels)) {
        _tooltipContent.value = state;
      }
    }
    if (shouldShow == _tooltipVisible) return;
    _tooltipVisible = shouldShow;
    if (shouldShow) {
      _setTooltipPortalVisible(true);
      _tooltipAnimation.forward();
    } else if (_disableAnimations) {
      _tooltipAnimation.value = 0;
      _setTooltipPortalVisible(false);
    } else {
      _tooltipAnimation.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sliderHeight = widget.seekTargetHeight;
    final showFineScrubBadge = _sliderDragging && _scrubScale < 1.0;
    final fineScrubText = _scrubScale <= 0.25 ? '0.25×' : '0.5×';
    final slider = CompositedTransformTarget(
      key: widget.sliderKey,
      link: _layerLink,
      child: MouseRegion(
        hitTestBehavior: HitTestBehavior.translucent,
        onEnter: (event) {
          _setSliderHovered(true);
          widget.onHover(event.localPosition);
        },
        onHover: (event) => widget.onHover(event.localPosition),
        onExit: (_) {
          _setSliderHovered(false);
          widget.onHoverExit();
        },
        child: SizedBox(
          height: sliderHeight,
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: widget.staticLayer),
              Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (event) {
                  _scrubPointer ??= event.pointer;
                  if (_scrubPointer != event.pointer) return;
                  _ignoreCancelledEnd = false;
                  _setPointerDown(true);
                  if (!_sliderDragging) {
                    _resetFineScrub();
                    _scrubScale = _scrubScaleForOffset(event.localPosition);
                  }
                  _lastPointerLocalX = event.localPosition.dx;
                },
                onPointerMove: (event) {
                  if (_scrubPointer == event.pointer) {
                    _handlePointerMoveScrub(event);
                  }
                },
                onPointerUp: (event) {
                  if (_scrubPointer != event.pointer) return;
                  _scrubPointer = null;
                  _setPointerDown(false);
                },
                onPointerCancel: (event) {
                  if (_scrubPointer != event.pointer) return;
                  widget.onChangeCancel();
                },
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    end: (_sliderHovered || _sliderDragging || _pointerDown)
                        ? 1.0
                        : 0.0,
                  ),
                  duration:
                      (_disableAnimations ||
                          !TickerMode.valuesOf(context).enabled)
                      ? Duration.zero
                      : widget.floating
                      ? const Duration(milliseconds: 200)
                      : kAppMotionFast,
                  curve: kAppSpringCurve,
                  builder: (context, engagement, child) {
                    final baseTheme = sessionDetailProgressSliderTheme(
                      context,
                      widget.primaryColor,
                    );
                    final sliderTheme = engagement == 0.0 && !widget.floating
                        ? baseTheme
                        : baseTheme.copyWith(
                            trackHeight: 3.0 + 2.0 * engagement,
                            thumbShape: RoundSliderThumbShape(
                              enabledThumbRadius: widget.floating
                                  ? 6 * engagement
                                  : 6.0 + 2.0 * engagement,
                              elevation: 2,
                              pressedElevation: 5,
                            ),
                          );
                    return SliderTheme(data: sliderTheme, child: child!);
                  },
                  child: ValueListenableBuilder<_ProgressSliderValue>(
                    valueListenable: widget.sliderValue,
                    builder: (context, value, _) {
                      return Slider(
                        max: value.maxMillis,
                        value: value.sliderValue,
                        secondaryTrackValue: value.bufferedValue,
                        onChangeStart: value.canSeek
                            ? (v) {
                                _setSliderDragging(true);
                                _fineValueMs = v;
                                _usedFineScrub = _scrubScale < 1.0;
                                widget.onChangeStart(v);
                              }
                            : null,
                        onChanged: value.canSeek
                            ? (v) {
                                if (_usedFineScrub) {
                                  return;
                                }
                                _fineValueMs = v;
                                widget.onChanged(v);
                              }
                            : null,
                        onChangeEnd: value.canSeek
                            ? (v) {
                                if (_ignoreCancelledEnd) {
                                  // Slider delivers an end callback for a
                                  // cancelled drag as well as for release.
                                  _ignoreCancelledEnd = false;
                                  return;
                                }
                                final resolved = _usedFineScrub
                                    ? (_fineValueMs ?? v)
                                    : v;
                                _resetFineScrub();
                                _pointerDown = false;
                                _setSliderDragging(false);
                                widget.onChangeEnd(resolved);
                              }
                            : null,
                        semanticFormatterCallback: (rawValue) {
                          final position = Duration(
                            milliseconds: rawValue.round(),
                          );
                          return '${formatDurationCompact(position)} / '
                              '${formatDurationCompact(value.duration)}';
                        },
                      );
                    },
                  ),
                ),
              ),
              Positioned(
                top: sliderHeight / 2 - 32,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: AppDeferredFade(
                      visible: showFineScrubBadge,
                      beginScale: 0.88,
                      fadeInDuration: const Duration(milliseconds: 160),
                      fadeOutDuration: const Duration(milliseconds: 140),
                      scaleCurve: kAppSpringBackCurve,
                      child: DecoratedBox(
                        key: const ValueKey('progress_fine_scrub_badge'),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHigh.withValues(
                            alpha: 0.94,
                          ),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: widget.primaryColor.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          child: Text(
                            fineScrubText,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: widget.primaryColor,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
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
    return OverlayPortal(
      controller: _tooltipPortalController,
      overlayChildBuilder: (context) => Align(
        alignment: Alignment.topLeft,
        child: MovingFollower(
          link: _layerLink,
          position: _tooltipLeft,
          travel: const Offset(1, 0),
          followerAnchor: Alignment.bottomLeft,
          offset: Offset(0, sliderHeight / 2 - (widget.floating ? 12 : 18)),
          child: AppInteractionEffects.of(context).buildScaleTransition(
            scale: Tween<double>(begin: 0.92, end: 1).animate(_tooltipOpacity),
            alignment: Alignment.bottomLeft,
            child: FadeTransition(
              opacity: _tooltipOpacity,
              child: ValueListenableBuilder<_ProgressTooltipState?>(
                valueListenable: _tooltipContent,
                builder: (context, content, _) => content == null
                    ? const SizedBox.shrink()
                    : _TimeSegmentDragTooltip(
                        labels: content.labels,
                        hoverTimeText: content.hoverTimeText,
                        compact: widget.floating,
                      ),
              ),
            ),
          ),
        ),
      ),
      child: widget.trailingTimecodes
          ? Row(
              children: [
                Expanded(child: slider),
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 156,
                    maxHeight: 22,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ValueListenableBuilder<_ProgressTimecodeValue>(
                      valueListenable: widget.timecodeValue,
                      builder: (context, value, _) {
                        final total = value.durationSeconds == null
                            ? '--:--'
                            : value.widthText;
                        return TimecodeLabel(
                          compact: true,
                          fontSize: 12,
                          text: '${value.elapsedText} / $total',
                          reserveText: '${value.widthText} / $total',
                          alignEnd: true,
                        );
                      },
                    ),
                  ),
                ),
              ],
            )
          : widget.tooltipOnly
          ? slider
          : widget.inlineTimecodes
          ? ValueListenableBuilder<_ProgressTimecodeValue>(
              valueListenable: widget.timecodeValue,
              child: slider,
              builder: (context, value, child) {
                final widthText = value.widthText;
                return LayoutBuilder(
                  builder: (context, constraints) {
                    final tight = constraints.maxWidth < 260;
                    final gap = tight ? 4.0 : 8.0;
                    Widget timecode(Widget label, Alignment alignment) => tight
                        ? ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: max(0.0, constraints.maxWidth * 0.28),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: alignment,
                              child: label,
                            ),
                          )
                        : label;
                    return Row(
                      children: [
                        timecode(
                          TimecodeLabel(
                            compact: widget.floating,
                            text: value.elapsedText,
                            reserveText: widthText,
                          ),
                          Alignment.centerLeft,
                        ),
                        SizedBox(width: gap),
                        Expanded(child: child!),
                        SizedBox(width: gap),
                        timecode(
                          TimecodeLabel(
                            compact: widget.floating,
                            text: value.remainingText,
                            reserveText: '-$widthText',
                            alignEnd: true,
                          ),
                          Alignment.centerRight,
                        ),
                      ],
                    );
                  },
                );
              },
            )
          : Column(
              children: [
                slider,
                Transform.translate(
                  offset:
                      SliderTheme.of(context).trackShape is AudioWaveformTrack
                      ? Offset.zero
                      : const Offset(0, -8),
                  child: ValueListenableBuilder<_ProgressTimecodeValue>(
                    valueListenable: widget.timecodeValue,
                    builder: (context, value, child) =>
                        _ProgressTimecodeRow(value: value),
                  ),
                ),
              ],
            ),
    );
  }
}

class _ProgressTimecodeRow extends StatelessWidget {
  const _ProgressTimecodeRow({required this.value});

  final _ProgressTimecodeValue value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: sessionDetailProgressTrackInset,
      ),
      child: Row(
        children: [
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: TimecodeLabel(text: value.elapsedText),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: TimecodeLabel(text: value.remainingText, alignEnd: true),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressBarStaticLayer extends StatelessWidget {
  const _ProgressBarStaticLayer({
    required this.session,
    required this.labels,
    required this.selectedSegmentId,
    required this.colorScheme,
  });

  final PlaybackSessionSnapshot session;
  final List<TimeSegmentLabel> labels;
  final String? selectedSegmentId;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration?>(
      stream: session.durationStream,
      initialData: session.duration,
      builder: (context, snapshot) {
        final duration = snapshot.data ?? Duration.zero;
        final paintLabels = duration.inMilliseconds > 0
            ? labels
            : const <TimeSegmentLabel>[];
        return RepaintBoundary(
          child: CustomPaint(
            painter: _TimeSegmentProgressPainter(
              waveform:
                  SliderTheme.of(context).trackShape is AudioWaveformTrack,
              labels: paintLabels,
              duration: duration,
              selectedSegmentId: selectedSegmentId,
              colorScheme: colorScheme,
            ),
          ),
        );
      },
    );
  }
}

class _ProgressTooltipState {
  const _ProgressTooltipState({
    required this.labels,
    this.hoverTimeText,
    required this.left,
  });

  final List<TimeSegmentLabel> labels;
  final String? hoverTimeText;
  final double left;

  @override
  bool operator ==(Object other) {
    return other is _ProgressTooltipState &&
        listEquals(other.labels, labels) &&
        other.hoverTimeText == hoverTimeText &&
        other.left == left;
  }

  @override
  int get hashCode => Object.hash(Object.hashAll(labels), hoverTimeText, left);
}

class _TimeSegmentProgressPainter extends CustomPainter {
  _TimeSegmentProgressPainter({
    required this.waveform,
    required this.labels,
    required this.duration,
    required this.selectedSegmentId,
    required this.colorScheme,
  });

  final bool waveform;
  final List<TimeSegmentLabel> labels;
  final Duration duration;
  final String? selectedSegmentId;
  final ColorScheme colorScheme;
  double? _markerWidth;
  List<({double x, double top})> _markers = const [];
  @visibleForTesting
  int debugMarkerLayoutBuilds = 0;
  @visibleForTesting
  List<({double x, double top})> get debugMarkers => _markers;

  void _layoutMarkers(Rect trackRect) {
    if (_markerWidth == trackRect.width) return;
    _markerWidth = trackRect.width;
    assert(() {
      debugMarkerLayoutBuilds++;
      return true;
    }());
    final positions = <double>[
      for (final label in labels)
        for (final position in [label.start, label.end])
          trackRect.left +
              trackRect.width *
                  (position.inMilliseconds / duration.inMilliseconds).clamp(
                    0.0,
                    1.0,
                  ),
    ];
    final sorted = List<double>.of(positions)..sort();
    final counts = List<int>.filled(sorted.length + 1, 0);
    int boundary(double value, {double offset = 0, bool afterEqual = false}) {
      var low = 0;
      var high = sorted.length;
      while (low < high) {
        final mid = (low + high) ~/ 2;
        final difference = sorted[mid] - value;
        if (difference < offset || (afterEqual && difference == offset)) {
          low = mid + 1;
        } else {
          high = mid;
        }
      }
      return low;
    }

    int prefixCount(int end) {
      var count = 0;
      for (var index = end; index > 0; index -= index & -index) {
        count += counts[index];
      }
      return count;
    }

    // Preserve original drawing order and strict 14px overlap parity without
    // scanning every preceding marker on every progress repaint.
    _markers = [];
    for (final x in positions) {
      final nearby =
          prefixCount(boundary(x, offset: 14)) -
          prefixCount(boundary(x, offset: -14, afterEqual: true));
      for (
        var index = boundary(x) + 1;
        index < counts.length;
        index += index & -index
      ) {
        counts[index]++;
      }
      _markers.add((x: x, top: nearby.isOdd ? 7.0 : 0.0));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (labels.isEmpty || duration.inMilliseconds <= 0) return;
    const trackStart = sessionDetailProgressTrackInset;
    final trackWidth = _progressTrackWidth(size.width);
    final trackY = size.height / 2.0;
    final trackRect = Rect.fromLTWH(trackStart, trackY - 2.5, trackWidth, 5);

    for (final label in labels) {
      final color = Color(label.colorValue);
      final startRatio = label.start.inMilliseconds / duration.inMilliseconds;
      final endRatio = label.end.inMilliseconds / duration.inMilliseconds;
      final left = trackStart + trackWidth * startRatio.clamp(0.0, 1.0);
      final right = trackStart + trackWidth * endRatio.clamp(0.0, 1.0);
      if (right <= left) continue;
      final selected = label.id == selectedSegmentId;
      final segmentRect = Rect.fromLTRB(left, trackY - 3, right, trackY + 3);
      final rrect = RRect.fromRectAndRadius(
        segmentRect,
        const Radius.circular(4),
      );
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = color.withValues(alpha: selected ? 0.72 : 0.38)
          ..style = PaintingStyle.fill,
      );
      if (selected) {
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = colorScheme.onSurface.withValues(alpha: 0.78)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
      }
    }

    _layoutMarkers(trackRect);
    for (var index = 0; index < labels.length; index++) {
      final label = labels[index];
      _drawMarker(
        canvas,
        trackRect,
        _markers[index * 2],
        Color(label.colorValue),
      );
      _drawMarker(
        canvas,
        trackRect,
        _markers[index * 2 + 1],
        Color(label.colorValue),
      );
    }
  }

  void _drawMarker(
    Canvas canvas,
    Rect trackRect,
    ({double x, double top}) marker,
    Color color,
  ) {
    final x = marker.x;
    final lowerTop = max(7.0, trackRect.center.dy - 21);
    final top = waveform ? lowerTop - marker.top : marker.top;
    final body = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(x, top + 3), width: 10, height: 6),
      const Radius.circular(2),
    );
    canvas.drawRRect(body, Paint()..color = color);
    final pointerTipY = waveform
        ? max(top + 6, trackRect.center.dy - 13)
        : trackRect.top - 1;
    final pointer = Path()
      ..moveTo(x - 3, top + 6)
      ..lineTo(x + 3, top + 6)
      ..lineTo(x, pointerTipY)
      ..close();
    canvas.drawPath(pointer, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _TimeSegmentProgressPainter oldDelegate) {
    return oldDelegate.waveform != waveform ||
        oldDelegate.labels != labels ||
        oldDelegate.duration != duration ||
        oldDelegate.selectedSegmentId != selectedSegmentId ||
        oldDelegate.colorScheme != colorScheme;
  }
}

class _TimeSegmentDragTooltip extends StatelessWidget {
  const _TimeSegmentDragTooltip({
    required this.labels,
    this.hoverTimeText,
    this.compact = false,
  });

  final List<TimeSegmentLabel> labels;
  final String? hoverTimeText;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 192),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: appFloatingSurfaceColor(cs).withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(tokens.radiusControl),
          border: Border.all(
            color: appOverlayBorderColor(cs, tokens, elevated: true),
          ),
          boxShadow: [
            BoxShadow(
              color: cs.shadow.withValues(alpha: 0.14),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Padding(
          padding: compact
              ? const EdgeInsets.symmetric(horizontal: 6, vertical: 3)
              : const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (hoverTimeText != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  child: Text(
                    hoverTimeText!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurface,
                      fontWeight: isWindows ? FontWeight.w600 : FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ...labels.map(
                (label) => DecoratedBox(
                  decoration: BoxDecoration(
                    color: appReadableAccentColor(
                      Color(label.colorValue),
                      appFloatingSurfaceColor(cs),
                    ).withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    child: Text(
                      label.name,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurface,
                        fontWeight: isWindows
                            ? FontWeight.w600
                            : FontWeight.w800,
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
  }
}

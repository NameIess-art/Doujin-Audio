import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/media/subtitle_parser.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../application/playback_session_snapshot.dart';

import '../application/playback_session.dart' show PlaybackPositionSample;

typedef PlaybackPositionUiSnapshot = PlaybackPositionSample;

class PlaybackPositionUiGate extends ChangeNotifier {
  PlaybackPositionUiGate({
    required PlaybackSessionSnapshot session,
    UiInteractionCoordinator? interactionCoordinator,
    this.minUpdateInterval = const Duration(milliseconds: 32),
    this.deferDuringInteraction = true,
    this.includeBufferedPosition = true,
    this.alignToFrame = false,
    bool animatePosition = false,
    int? animationStepResolution,
    this.maxAnimationInterval,
  }) : _animationStepResolution = animationStepResolution,
       _session = session,
       _interactionCoordinator =
           interactionCoordinator ?? UiInteractionCoordinator.instance,
       _value = session.progress {
    _publishedValue = _value;
    _clock.start();
    if (animatePosition) {
      _positionTicker = Ticker(_tickDisplayPosition);
      _restartPositionAnimation(reanchor: true);
    }
    _bindSession();
    _interactionCoordinator.addListener(_handleInteractionChanged);
  }

  final UiInteractionCoordinator _interactionCoordinator;
  final Duration minUpdateInterval;
  final bool deferDuringInteraction;
  final bool includeBufferedPosition;
  final bool alignToFrame;
  int? _animationStepResolution;
  int? get animationStepResolution => _animationStepResolution;
  set animationStepResolution(int? resolution) {
    if (resolution == _animationStepResolution) return;
    _animationStepResolution = resolution;
    final ticker = _positionTicker;
    if (ticker == null || (!ticker.isActive && _positionTimer == null)) return;
    // A resize changes sampling cadence, not the age of the native position.
    final age = ticker.isActive
        ? _tickerElapsed - _sampleAt
        : Duration(milliseconds: _clock.elapsedMilliseconds - _sampleWallMs);
    _restartPositionAnimation(reanchor: false, sampleAge: age);
  }
  final Duration? maxAnimationInterval;
  final Stopwatch _clock = Stopwatch();
  PlaybackSessionSnapshot _session;
  PlaybackPositionUiSnapshot _value;
  late PlaybackPositionUiSnapshot _publishedValue;
  Object? _pendingPublish;
  StreamSubscription<PlaybackPositionSample>? _progressSub;
  Timer? _throttleTimer;
  Timer? _positionTimer;
  Duration? _positionTimerInterval;
  int? _frameFlushCallbackId;
  bool _disposed = false;
  bool _dirty = false;
  bool _tickerModeEnabled = true;
  bool _postFramePublishScheduled = false;
  bool _postFramePublishForce = false;
  int? _lastNotifyMs;
  int _sessionGeneration = 0;
  static const _maximumPredictionAge = Duration(milliseconds: 750);
  static const _timerStepThresholdMs = 50;
  Ticker? _positionTicker;
  bool _positionAnimationEnabled = true;
  Duration? _animatedPosition;
  Duration? _publishedAnimatedPosition;
  Duration _tickerElapsed = Duration.zero;
  Duration _sampleAt = Duration.zero;
  int _sampleWallMs = 0;

  PlaybackPositionUiSnapshot get value => _value;
  Duration get displayPosition => _animatedPosition ?? _value.position;

  set positionAnimationEnabled(bool enabled) {
    if (_positionTicker == null || _positionAnimationEnabled == enabled) return;
    _positionAnimationEnabled = enabled;
    _restartPositionAnimation(reanchor: true);
    _publish(force: true);
  }

  /// Reads the committed seek position before its progress event is delivered.
  void syncPosition(Duration position) {
    _updateValue(_value.copyWith(position: position), reanchor: true);
  }

  bool get tickerModeEnabled => _tickerModeEnabled;

  set tickerModeEnabled(bool enabled) {
    if (_tickerModeEnabled == enabled) return;
    _tickerModeEnabled = enabled;
    _restartPositionAnimation(reanchor: true);
    if (enabled && (_dirty || _positionTicker != null)) {
      _publish(force: true);
    }
  }

  void updateSession(PlaybackSessionSnapshot session) {
    if (identical(_session, session)) return;
    final streamsChanged =
        _session.id != session.id ||
        _session.progressStream != session.progressStream;
    final trackChanged = _session.currentTrackPath != session.currentTrackPath;
    final playbackChanged =
        _session.effectivePlaying != session.effectivePlaying ||
        _session.state.processing != session.state.processing ||
        _session.effectiveSpeed != session.effectiveSpeed;
    _session = session;
    if (streamsChanged) {
      _sessionGeneration++;
      _cancelScheduledFlush();
      _unbindSession();
      _value = session.progress;
      _dirty = false;
      _bindSession();
      _restartPositionAnimation(reanchor: true);
      _publish(force: true);
    } else {
      final nextValue = _value.copyWith(
        position: trackChanged || (playbackChanged && _positionTicker != null)
            ? session.position
            : null,
        duration: session.duration,
        bufferedPosition: session.bufferedPosition,
      );
      if (trackChanged) {
        _value = nextValue;
        _restartPositionAnimation(reanchor: true);
        _publish(force: true);
      } else {
        _updateValue(nextValue, reanchor: playbackChanged);
      }
    }
  }

  void _bindSession() {
    final generation = _sessionGeneration;
    _progressSub = _session.progressStream.listen((sample) {
      if (_disposed || generation != _sessionGeneration) return;
      if (includeBufferedPosition) {
        _updateValue(sample);
      } else if (sample.isDiscontinuous ||
          _value.position != sample.position ||
          _value.duration != sample.duration) {
        _updateValue(
          sample.copyWith(bufferedPosition: _value.bufferedPosition),
        );
      }
    });
  }

  void _unbindSession() {
    unawaited(_progressSub?.cancel());
    _progressSub = null;
  }

  void _updateValue(
    PlaybackPositionUiSnapshot nextValue, {
    bool reanchor = false,
  }) {
    if (_value == nextValue &&
        !((reanchor || nextValue.isDiscontinuous) && _positionTicker != null)) {
      return;
    }
    final previousValue = _value;
    _value = nextValue;
    if (reanchor ||
        nextValue.isDiscontinuous ||
        previousValue.position != nextValue.position ||
        previousValue.duration != nextValue.duration) {
      _restartPositionAnimation(
        reanchor:
            reanchor ||
            nextValue.isDiscontinuous ||
            nextValue.position < previousValue.position ||
            nextValue.duration != previousValue.duration ||
            nextValue.position - displayPosition > _maximumPredictionAge,
      );
    }
    _dirty = true;
    if (_pendingPublish != null) return;
    final pending = _pendingPublish = Object();
    // Coalesce same-turn updates and let an intervening session replacement
    // invalidate a queued publication before notifying the widget.
    scheduleMicrotask(() {
      if (_disposed || !identical(_pendingPublish, pending)) return;
      _pendingPublish = null;
      _publish();
    });
  }

  void _publish({bool force = false}) {
    if (_disposed) return;
    if (force) {
      _pendingPublish = null;
      _cancelScheduledFlush();
    }
    if (_value == _publishedValue &&
        _animatedPosition == _publishedAnimatedPosition) {
      _dirty = false;
      return;
    }
    if (!_tickerModeEnabled ||
        (deferDuringInteraction && _interactionCoordinator.isInteracting)) {
      _dirty = true;
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _dirty = true;
      _postFramePublishForce = _postFramePublishForce || force;
      if (!_postFramePublishScheduled) {
        _postFramePublishScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _postFramePublishScheduled = false;
          final shouldForce = _postFramePublishForce;
          _postFramePublishForce = false;
          if (!_disposed && _dirty) {
            _publish(force: shouldForce);
          }
        });
      }
      return;
    }
    final now = _clock.elapsedMilliseconds;
    final lastNotify = _lastNotifyMs;
    if (!force &&
        minUpdateInterval > Duration.zero &&
        lastNotify != null &&
        now - lastNotify < minUpdateInterval.inMilliseconds) {
      _dirty = true;
      _scheduleThrottleFlush(
        Duration(
          milliseconds: minUpdateInterval.inMilliseconds - (now - lastNotify),
        ),
      );
      return;
    }
    _cancelScheduledFlush();
    _dirty = false;
    _lastNotifyMs = now;
    _publishedValue = _value;
    _publishedAnimatedPosition = _animatedPosition;
    notifyListeners();
  }

  bool get _isUiActive =>
      _tickerModeEnabled &&
      !(deferDuringInteraction && _interactionCoordinator.isInteracting);

  void _stopPositionAnimation() {
    _positionTicker?.stop();
    _positionTimer?.cancel();
    _positionTimer = null;
    _positionTimerInterval = null;
  }

  Duration? _timerStepInterval(Duration duration) {
    final resolution = animationStepResolution;
    if (resolution == null || resolution <= 0) return null;
    final speed = _session.effectiveSpeed;
    if (speed <= 0) return null;
    var stepMs = (duration.inMilliseconds / resolution / speed).round();
    final maxMs = maxAnimationInterval?.inMilliseconds;
    if (maxMs != null && maxMs > 0 && stepMs > maxMs) {
      stepMs = maxMs;
    }
    if (stepMs < _timerStepThresholdMs) return null;
    final capped = stepMs.clamp(
      _timerStepThresholdMs,
      _maximumPredictionAge.inMilliseconds,
    );
    return Duration(milliseconds: capped);
  }

  void _restartPositionAnimation({
    required bool reanchor,
    Duration sampleAge = Duration.zero,
  }) {
    final ticker = _positionTicker;
    if (ticker == null) return;
    final duration = _value.duration;
    final shouldAnimate =
        _positionAnimationEnabled &&
        _isUiActive &&
        _session.effectivePlaying &&
        _session.state.processing == PlaybackProcessingStatus.ready &&
        duration != null &&
        _value.position < duration;
    if (reanchor || !shouldAnimate || _value.position > displayPosition) {
      _animatedPosition = shouldAnimate ? _value.position : null;
    }
    if (!shouldAnimate) {
      _stopPositionAnimation();
      return;
    }
    final timerStep = _timerStepInterval(duration);
    if (timerStep != null) {
      ticker.stop();
      _sampleWallMs = _clock.elapsedMilliseconds - sampleAge.inMilliseconds;
      if (!reanchor && _positionTimerInterval == timerStep) return;
      _positionTimer?.cancel();
      _positionTimerInterval = timerStep;
      _positionTimer = Timer.periodic(timerStep, (_) {
        _tickTimerPosition();
      });
      return;
    }
    _positionTimer?.cancel();
    _positionTimer = null;
    _positionTimerInterval = null;
    if (!ticker.isActive) {
      _tickerElapsed = Duration.zero;
      ticker.start();
    }
    _sampleAt = _tickerElapsed - sampleAge;
  }

  void _tickTimerPosition() {
    if (_disposed) {
      _stopPositionAnimation();
      return;
    }
    final ageMs = _clock.elapsedMilliseconds - _sampleWallMs;
    if (ageMs > _maximumPredictionAge.inMilliseconds) {
      _stopPositionAnimation();
      return;
    }
    final duration = _value.duration;
    if (duration == null) {
      _stopPositionAnimation();
      return;
    }
    final estimatedMicros =
        _value.position.inMicroseconds +
        (ageMs * 1000 * _session.effectiveSpeed).round();
    final next = Duration(
      microseconds: estimatedMicros.clamp(0, duration.inMicroseconds),
    );
    if (next > displayPosition) {
      _animatedPosition = next;
      _publish(force: true);
    }
    if (next >= duration) _stopPositionAnimation();
  }

  void _tickDisplayPosition(Duration elapsed) {
    _tickerElapsed = elapsed;
    final age = elapsed - _sampleAt;
    if (age > _maximumPredictionAge) {
      // Stop advancing if native playback has stopped delivering samples.
      _positionTicker!.stop();
      return;
    }
    final estimatedMicros =
        _value.position.inMicroseconds +
        (age.inMicroseconds * _session.effectiveSpeed).round();
    final duration = _value.duration!;
    final next = Duration(
      microseconds: estimatedMicros.clamp(0, duration.inMicroseconds),
    );
    if (next > displayPosition) {
      _animatedPosition = next;
      _publish(force: true);
    }
    if (next >= duration) _positionTicker!.stop();
  }

  void _cancelScheduledFlush() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    final callbackId = _frameFlushCallbackId;
    if (callbackId != null) {
      _frameFlushCallbackId = null;
      SchedulerBinding.instance.cancelFrameCallbackWithId(callbackId);
    }
  }

  void _scheduleFrameFlush() {
    if (_frameFlushCallbackId != null || _disposed) return;
    _frameFlushCallbackId = SchedulerBinding.instance.scheduleFrameCallback((
      _,
    ) {
      _frameFlushCallbackId = null;
      if (!_disposed && _dirty) _publish(force: true);
    });
  }

  void _scheduleThrottleFlush(Duration delay) {
    if (_throttleTimer != null || _frameFlushCallbackId != null || _disposed) {
      return;
    }
    _throttleTimer = Timer(delay, () {
      _throttleTimer = null;
      if (_disposed || !_dirty) return;
      if (alignToFrame) {
        _scheduleFrameFlush();
      } else {
        _publish(force: true);
      }
    });
  }

  void _handleInteractionChanged() {
    if (deferDuringInteraction && _positionTicker != null) {
      if (_isUiActive) {
        _restartPositionAnimation(reanchor: false);
      } else {
        _stopPositionAnimation();
      }
    }
    if (!_interactionCoordinator.isInteracting && _dirty) {
      _publish(force: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingPublish = null;
    _sessionGeneration++;
    _cancelScheduledFlush();
    _stopPositionAnimation();
    _clock.stop();
    _positionTicker?.dispose();
    _interactionCoordinator.removeListener(_handleInteractionChanged);
    _unbindSession();
    super.dispose();
  }
}

class SubtitleTextCache {
  String? _trackPath;
  SubtitleTrack? _track;
  SubtitleCue? _cue;
  String? _text;
  bool _persistent = false;
  bool _windowValid = false;
  Duration? _windowStart;
  Duration? _windowEnd;

  String? resolve({
    required String trackPath,
    required Duration position,
    required SubtitleTrack? track,
    bool persistent = false,
  }) {
    final sameContext =
        _trackPath == trackPath &&
        identical(_track, track) &&
        _persistent == persistent;
    if (!sameContext) {
      _trackPath = trackPath;
      _track = track;
      _persistent = persistent;
      _cue = null;
      _text = null;
      _windowValid = false;
      _windowStart = null;
      _windowEnd = null;
    }
    if (track == null) return null;
    final effectivePosition = position - track.offset;
    if (_windowValid &&
        (_windowStart == null || effectivePosition >= _windowStart!) &&
        (_windowEnd == null || effectivePosition < _windowEnd!)) {
      return _text;
    }
    final resolved = track.cueWindowAt(position, persistent: persistent);
    _windowValid = true;
    _windowStart = resolved.validStart;
    _windowEnd = resolved.validEnd;
    final nextCue = resolved.cue;
    if (identical(nextCue, _cue)) {
      return _text;
    }
    _cue = nextCue;
    final text = nextCue?.text.trim();
    _text = text == null || text.isEmpty ? null : text;
    return _text;
  }

  void clear() {
    _trackPath = null;
    _track = null;
    _cue = null;
    _text = null;
    _persistent = false;
    _windowValid = false;
    _windowStart = null;
    _windowEnd = null;
  }
}

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/platform/subtitle_overlay_platform_service.dart';
import 'playback_session.dart';
import 'playback_subtitle_service.dart';

typedef SubtitleOverlayStopTimerFactory =
    Timer Function(Duration duration, void Function() callback);

bool shouldRequestSubtitleOverlayPermission({required bool isAndroid}) {
  return isAndroid;
}

typedef SubtitleOverlayRuntimeStyle = ({
  double? fontSize,
  String? backgroundColor,
  String? textColor,
  double? backgroundOpacity,
  String? fontFamily,
  double? borderDepth,
});

typedef SubtitleOverlayTarget = ({
  PlaybackSession session,
  String trackPath,
  String? source,
  bool ready,
});

final class SubtitleOverlayController {
  SubtitleOverlayController({
    SubtitleOverlayPlatformService? platform,
    SubtitleOverlayStopTimerFactory? stopTimerFactory,
  }) : _platform = platform ?? SubtitleOverlayPlatformService(),
       _stopTimerFactory = stopTimerFactory ?? Timer.new;

  final SubtitleOverlayPlatformService _platform;
  final SubtitleOverlayStopTimerFactory _stopTimerFactory;
  Timer? _stopTimer;
  bool _disposed = false;
  int _commandGeneration = 0;

  bool _runtimeRunning = false;
  bool _runtimeSyncing = false;
  bool _runtimeSyncPending = false;
  int _runtimeGeneration = 0;
  final _positionSubscriptions =
      <PlaybackSession, StreamSubscription<Duration>>{};
  final _cues = <PlaybackSession, ({String trackPath, String text})>{};
  PlaybackSubtitleService? _observedRuntimeSubtitles;
  List<SubtitleOverlayEntry>? _lastRuntimeFrame;
  SubtitleOverlayRuntimeStyle? _appliedRuntimeStyle;
  bool Function()? _isRuntimeEnabled;
  List<SubtitleOverlayTarget> Function()? _runtimeTargets;
  PlaybackSubtitleService Function()? _runtimeSubtitles;
  SubtitleOverlayRuntimeStyle Function()? _runtimeStyle;
  bool get _runtimeEnabled => !_disposed && _isRuntimeEnabled?.call() == true;

  bool get hasActiveOrPendingRuntime =>
      _runtimeRunning ||
      _runtimeSyncing ||
      _stopTimer != null ||
      _positionSubscriptions.isNotEmpty ||
      _observedRuntimeSubtitles != null;

  void attachRuntime({
    required bool Function() enabled,
    required List<SubtitleOverlayTarget> Function() targets,
    required PlaybackSubtitleService Function() subtitles,
    required SubtitleOverlayRuntimeStyle Function() style,
  }) {
    _isRuntimeEnabled = enabled;
    _runtimeTargets = targets;
    _runtimeSubtitles = subtitles;
    _runtimeStyle = style;
  }

  Future<void> detachRuntime() {
    final stopped = stopRuntime(immediate: true);
    _isRuntimeEnabled = null;
    _runtimeTargets = null;
    _runtimeSubtitles = null;
    _runtimeStyle = null;
    return stopped;
  }

  void requestRuntimeSync() {
    _runtimeGeneration++;
    unawaited(_syncRuntime());
  }

  bool _isRuntimeRequestCurrent(
    int generation,
    List<SubtitleOverlayTarget> targets,
  ) =>
      _runtimeEnabled &&
      generation == _runtimeGeneration &&
      listEquals(_runtimeTargets?.call(), targets);

  Future<void> _syncRuntime() async {
    if (_runtimeSyncing) {
      _runtimeSyncPending = true;
      return;
    }
    final generation = _runtimeGeneration;
    _runtimeSyncing = true;
    try {
      final targets = _runtimeEnabled
          ? _runtimeTargets!()
          : const <SubtitleOverlayTarget>[];
      if (targets.isEmpty ||
          (!_runtimeRunning && !targets.any((target) => target.ready))) {
        if (_runtimeRunning || _positionSubscriptions.isNotEmpty) {
          await stopRuntime(immediate: true);
        }
        return;
      }
      if (!_runtimeRunning) {
        final canDraw = await canDrawOverlays();
        if (!_isRuntimeRequestCurrent(generation, targets)) {
          if (!_runtimeEnabled) await stopRuntime(immediate: true);
          return;
        }
        if (!canDraw) {
          await stopRuntime(immediate: true);
          return;
        }
        // Apply style before showing the overlay so startup never flashes the
        // platform default style.
        await _applyRuntimeStyle();
        if (!_isRuntimeRequestCurrent(generation, targets)) {
          _appliedRuntimeStyle = null;
          if (!_runtimeEnabled) await stopRuntime(immediate: true);
          return;
        }
        final started = await startOverlay();
        if (!started || !_isRuntimeRequestCurrent(generation, targets)) {
          _appliedRuntimeStyle = null;
          if (started) await stopOverlay(immediate: true);
          if (!_runtimeEnabled) await stopRuntime(immediate: true);
          return;
        }
        _runtimeRunning = true;
      } else {
        await _applyRuntimeStyle();
        if (!_isRuntimeRequestCurrent(generation, targets)) {
          if (!_runtimeEnabled) await stopRuntime(immediate: true);
          return;
        }
      }
      _bindRuntimeTargets(targets);
      _updateRuntime();
    } finally {
      _runtimeSyncing = false;
      if (_runtimeSyncPending) {
        _runtimeSyncPending = false;
        unawaited(_syncRuntime());
      }
    }
  }

  Future<void> stopRuntime({bool immediate = false}) async {
    _runtimeGeneration++;
    _runtimeSyncPending = false;
    final wasRunning = _runtimeRunning;
    _runtimeRunning = false;
    _lastRuntimeFrame = null;
    _appliedRuntimeStyle = null;
    final unbound = _unbindRuntime();
    if (wasRunning || immediate) {
      if (!immediate) await _platform.updateSubtitle(const []);
      await stopOverlay(immediate: immediate);
    }
    await unbound;
  }

  Future<void> _unbindRuntime() async {
    _observedRuntimeSubtitles?.removeListener(_updateRuntime);
    _observedRuntimeSubtitles = null;
    final subscriptions = _positionSubscriptions.values.toList();
    _positionSubscriptions.clear();
    _cues.clear();
    await Future.wait(
      subscriptions.map((subscription) => subscription.cancel()),
    );
  }

  Future<void> _applyRuntimeStyle() {
    final style = _runtimeStyle!();
    final previous = _appliedRuntimeStyle;
    if (previous != null &&
        previous.fontSize == style.fontSize &&
        previous.backgroundColor == style.backgroundColor &&
        previous.textColor == style.textColor &&
        previous.backgroundOpacity == style.backgroundOpacity &&
        previous.fontFamily == style.fontFamily &&
        previous.borderDepth == style.borderDepth) {
      return Future<void>.value();
    }
    _appliedRuntimeStyle = style;
    return updateStyle(
      fontSize: style.fontSize,
      backgroundColor: style.backgroundColor,
      textColor: style.textColor,
      backgroundOpacity: style.backgroundOpacity,
      fontFamily: style.fontFamily,
      borderDepth: style.borderDepth,
    );
  }

  void _bindRuntimeTargets(List<SubtitleOverlayTarget> targets) {
    final sessions = targets.map((target) => target.session).toSet();
    for (final session in _positionSubscriptions.keys.toList()) {
      if (sessions.contains(session)) continue;
      unawaited(_positionSubscriptions.remove(session)?.cancel());
      _cues.remove(session);
    }

    final subtitles = _runtimeSubtitles!();
    if (!identical(_observedRuntimeSubtitles, subtitles)) {
      _observedRuntimeSubtitles?.removeListener(_updateRuntime);
      _observedRuntimeSubtitles = subtitles;
      subtitles.addListener(_updateRuntime);
    }

    for (final target in targets) {
      final session = target.session;
      _positionSubscriptions.putIfAbsent(
        session,
        () => session.positionStream.listen((position) {
          if (!_runtimeEnabled ||
              !_runtimeRunning ||
              !_positionSubscriptions.containsKey(session)) {
            return;
          }
          final current = _runtimeTargets!();
          for (final target in current) {
            if (target.session != session ||
                target.trackPath != session.currentTrackPath) {
              continue;
            }
            final cue = (
              trackPath: target.trackPath,
              text: _readCue(target, position),
            );
            if (_cues[session] != cue) {
              _cues[session] = cue;
              _sendFrame(current);
            }
            return;
          }
        }),
      );
    }
  }

  void _updateRuntime() {
    if (!_runtimeEnabled || !_runtimeRunning) return;
    final targets = _runtimeTargets!();
    for (final target in targets) {
      _cues[target.session] = (
        trackPath: target.trackPath,
        text: _readCue(target, target.session.position),
      );
    }
    _sendFrame(targets);
  }

  String _readCue(SubtitleOverlayTarget target, Duration position) =>
      target.ready && target.trackPath == target.session.currentTrackPath
      ? _observedRuntimeSubtitles!
                .readPlaybackSubtitle(
                  target.trackPath,
                  position,
                  loadIfMissing: false,
                )
                .text ??
            ''
      : '';

  void _sendFrame(List<SubtitleOverlayTarget> targets) {
    final frame = <SubtitleOverlayEntry>[];
    for (final target in targets) {
      final cue = _cues[target.session];
      final text =
          target.ready &&
              cue != null &&
              cue.trackPath == target.trackPath &&
              target.trackPath == target.session.currentTrackPath
          ? cue.text
          : '';
      frame.add((source: target.source, text: text));
    }
    if (listEquals(frame, _lastRuntimeFrame)) return;
    _lastRuntimeFrame = frame;
    unawaited(_platform.updateSubtitle(frame));
  }

  Future<bool> canDrawOverlays() => _platform.canDrawOverlays();

  Future<bool> openOverlaySettings() => _platform.openOverlaySettings();

  Future<bool> startOverlay() async {
    if (_disposed) return false;
    final generation = ++_commandGeneration;
    _stopTimer?.cancel();
    _stopTimer = null;
    if (!await _platform.startOverlay()) return false;
    if (_disposed || generation != _commandGeneration) {
      await _platform.stopOverlay();
      return false;
    }
    return true;
  }

  Future<void> stopOverlay({bool immediate = false}) async {
    final generation = ++_commandGeneration;
    _stopTimer?.cancel();
    _stopTimer = null;
    if (immediate) {
      await _doStop();
    } else {
      if (_disposed) return;
      _stopTimer = _stopTimerFactory(const Duration(milliseconds: 300), () {
        if (!_disposed && generation == _commandGeneration) {
          unawaited(_doStop());
        }
      });
    }
  }

  Future<void> _doStop() async {
    _stopTimer?.cancel();
    _stopTimer = null;
    await _platform.stopOverlay();
  }

  Future<void> updateStyle({
    double? fontSize,
    String? backgroundColor,
    String? textColor,
    double? backgroundOpacity,
    String? fontFamily,
    double? borderDepth,
  }) async {
    final args = <String, Object?>{
      'fontSize': fontSize,
      'backgroundColor': backgroundColor,
      'textColor': textColor,
      'backgroundOpacity': backgroundOpacity,
      'fontFamily': fontFamily,
      'borderDepth': borderDepth,
    }..removeWhere((_, value) => value == null);
    await _platform.updateStyle(args);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _runtimeGeneration++;
    final unbound = _unbindRuntime();
    _isRuntimeEnabled = null;
    _runtimeTargets = null;
    _runtimeSubtitles = null;
    _runtimeStyle = null;
    _disposed = true;
    _commandGeneration++;
    _stopTimer?.cancel();
    _stopTimer = null;
    await _platform.stopOverlay();
    await unbound;
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/logging/app_log_service.dart';
import '../../../core/platform/power_platform_service.dart';
import '../domain/playback_mode.dart';
import 'audio_state_services.dart';
import 'playback_session.dart';
import 'timer_runtime_calculator.dart';

part 'timer_persistence_coordinator.dart';

/// Owns timer state and timer-related platform power coordination.
final class TimerFacade {
  TimerFacade({
    required TimerService service,
    required this.powerPlatformService,
    Future<SharedPreferences> Function()? preferencesLoader,
    this.resumeFadeInDuration = const Duration(seconds: 10),
  }) : _service = service,
       _persistencePreferencesLoader =
           preferencesLoader ?? SharedPreferences.getInstance;

  factory TimerFacade.create({
    TimerService? service,
    PowerPlatformService? powerPlatformService,
    Future<SharedPreferences> Function()? preferencesLoader,
    Duration resumeFadeInDuration = const Duration(seconds: 10),
  }) {
    return TimerFacade(
      service: service ?? TimerService(),
      powerPlatformService: powerPlatformService ?? PowerPlatformService(),
      preferencesLoader: preferencesLoader,
      resumeFadeInDuration: resumeFadeInDuration,
    );
  }

  final Duration resumeFadeInDuration;
  Timer? _resumeFadeTimer;
  final _resumeFadeSessionIds = <String>{};
  double _resumeFadeMultiplier = 1.0;
  Future<bool?> Function(int, int)? _hasCompletedAutoResume;
  final _activeAutoResumes = <(int, int)>{};
  int _autoResumeSettingsRevision = 0;
  Timer? _trackEndFadeTimer;
  final _trackEndFades = <String, double>{};
  final _pendingTrackEndFades = <String>{};
  double _fadeMultiplier = 1.0;
  bool _trackEndBackgroundProgressActive = false;
  final TimerService _service;
  final PowerPlatformService powerPlatformService;
  final Future<SharedPreferences> Function() _persistencePreferencesLoader;
  SharedPreferences? _cachedPreferences;
  Future<void>? _nativeAlarmSync;
  bool _nativeAlarmSyncRequested = false;
  // Sessions retained for an armed countdown when Windows restarts with players paused.
  final _restoredCountdownSessions = <String>{};
  final _trackEndTargets = <String, String>{};
  final _armedTrackEndTargets = <String>{};
  Future<void>? _trackEndSync;
  Timer? _pendingDraftUpdate;
  int _trackEndGeneration = 0;
  Future<bool> Function(String sessionId, bool enabled) _setNativeTrackStop =
      _noopTrackStop;
  bool get _isWindows => defaultTargetPlatform == TargetPlatform.windows;
  bool _backgroundMode = false;
  static const TimerRuntimeCalculator _runtimeCalculator =
      TimerRuntimeCalculator();

  bool Function() _hasPlayingSession = () => false;
  Iterable<PlaybackSession> Function() _sessions = _emptySessions;
  Future<bool> Function(PlaybackSession session) _pauseSession = _falseSession;
  Future<bool> Function() _activateAudioSession = _falseAsync;
  Future<bool> Function(PlaybackSession session) _resumeSession = _falseSession;
  void Function() _onStateChanged = _noop;
  void Function() _onRuntimeRestored = _noop;
  void Function(double multiplier) _applyFadeMultiplier = _noopFade;
  void Function(String sessionId, double multiplier)
  _applySessionFadeMultiplier = _noopSessionFade;
  void Function(bool active) _onBackgroundProgressRequirementChanged =
      _noopBool;
  Future<void> Function(String sessionId) _flushSessionPersistence =
      _noopSessionPersistence;

  TimerStateSliceData get state => _service.slice.state;
  Stream<TimerStateSliceData> get states => _service.slice.stream;

  void syncPresentationState({bool? isInitialized}) {
    _service.syncSlice(
      isInitialized: isInitialized ?? _service.slice.state.isInitialized,
    );
  }

  bool get hasArmedRuntime => _runtimeCalculator.hasArmedRuntime(
    mode: _service.timerMode,
    duration: _service.timerDuration,
    waitingForPlayback: _service.timerWaitingForPlayback,
    active: _service.timerActive,
    endsAt: _service.timerEndsAt,
    autoResumeAt: _service.autoResumeAt,
    hasPausedByTimerSessionIds: _service.pausedByTimerSessionIds.isNotEmpty,
  );

  void attachRuntime({
    required bool Function() hasPlayingSession,
    required Iterable<PlaybackSession> Function() sessions,
    required Future<bool> Function(PlaybackSession session) pauseSession,
    required Future<bool> Function() activateAudioSession,
    required Future<bool> Function(PlaybackSession session) resumeSession,
    required void Function() onStateChanged,
    required void Function() onRuntimeRestored,
    required void Function(double multiplier) applyFadeMultiplier,
    Future<bool?> Function(int, int)? hasCompletedAutoResume,
    Future<void> Function(String sessionId)? flushSessionPersistence,
    Future<bool> Function(String sessionId, bool enabled)? setNativeTrackStop,
    void Function(String sessionId, double multiplier)?
    applySessionFadeMultiplier,
    void Function(bool active)? onBackgroundProgressRequirementChanged,
  }) {
    _hasPlayingSession = hasPlayingSession;
    _sessions = sessions;
    _pauseSession = pauseSession;
    _activateAudioSession = activateAudioSession;
    _resumeSession = resumeSession;
    _hasCompletedAutoResume = hasCompletedAutoResume;
    _onStateChanged = onStateChanged;
    _onRuntimeRestored = onRuntimeRestored;
    _applyFadeMultiplier = applyFadeMultiplier;
    _flushSessionPersistence =
        flushSessionPersistence ?? _noopSessionPersistence;
    _setNativeTrackStop = setNativeTrackStop ?? _noopTrackStop;
    _applySessionFadeMultiplier =
        applySessionFadeMultiplier ?? _noopSessionFade;
    _onBackgroundProgressRequirementChanged =
        onBackgroundProgressRequirementChanged ?? _noopBool;
    _trackEndBackgroundProgressActive = false;
    _syncTrackEndBackgroundProgress();
  }

  void detachRuntime() {
    _clearTrackEndTargets();
    _cancelPendingTrackEndFade();
    _cancelResumeFadeIn(restoreSessions: false);
    if (_trackEndBackgroundProgressActive) {
      _trackEndBackgroundProgressActive = false;
      _onBackgroundProgressRequirementChanged(false);
    }
    _hasPlayingSession = () => false;
    _sessions = _emptySessions;
    _pauseSession = _falseSession;
    _activateAudioSession = _falseAsync;
    _resumeSession = _falseSession;
    _hasCompletedAutoResume = null;
    _onStateChanged = _noop;
    _onRuntimeRestored = _noop;
    _applyFadeMultiplier = _noopFade;
    _applySessionFadeMultiplier = _noopSessionFade;
    _onBackgroundProgressRequirementChanged = _noopBool;
    _flushSessionPersistence = _noopSessionPersistence;
    _setNativeTrackStop = _noopTrackStop;
  }

  void configureTimer(TimerMode mode, Duration duration) {
    _cancelPendingDraftUpdate();
    if (_service.timerRemaining == Duration.zero) {
      _clearTrackEndTargets();
      _service.stopAfterCurrentTrack = false;
    }
    _service.timerDraftMode = mode;
    _service.timerDraftDuration = duration > Duration.zero
        ? duration
        : const Duration(minutes: 30);
    _cancelTimerInternal();
    _service.pausedByTimerSessionIds.clear();
    _service.timerMode = mode;
    _service.timerDuration = duration;
    _service.timerRemaining = duration;
    _service.timerEndsAt = null;
    _service.timerActive = false;
    _service.timerWaitingForPlayback = mode == TimerMode.trigger;
    if (mode == TimerMode.trigger && _hasPlayingSession()) {
      unawaited(saveSettings());
      startCountdown();
      return;
    }
    _changed();
    unawaited(saveSettings());
    unawaited(saveRuntime());
    unawaited(syncNativeAlarms());
  }

  void startCountdown() {
    if (_service.timerDuration == null || _service.timerActive) return;
    _service.timerGeneration++;
    _service.timerActive = true;
    _service.timerWaitingForPlayback = false;
    _service.timerRemaining = _service.timerDuration;
    _service.timerEndsAt = DateTime.now().add(_service.timerDuration!);
    _setFadeMultiplier(1.0);
    _scheduleCountdownTicks();
    _changed();
    unawaited(saveRuntime());
    unawaited(syncNativeAlarms());
  }

  void cancelTimer() {
    resetRuntimeState();
    _changed();
    unawaited(saveRuntime());
    unawaited(syncNativeAlarms());
  }

  void extendCountdown(Duration delta) {
    if (delta == Duration.zero || !_service.timerActive) return;
    final now = DateTime.now();
    final baseEndsAt =
        _service.timerEndsAt ??
        now.add(
          _service.timerRemaining ?? _service.timerDuration ?? Duration.zero,
        );
    final nextEndsAt = baseEndsAt.add(delta);
    final nextRemaining = nextEndsAt.difference(now);
    if (nextRemaining <= Duration.zero) return;
    _service.timerEndsAt = nextEndsAt;
    _service.timerRemaining = nextRemaining;
    final currentDuration = _service.timerDuration;
    final updatedDuration = currentDuration != null
        ? currentDuration + delta
        : nextRemaining;
    _service.timerDuration = updatedDuration > nextRemaining
        ? updatedDuration
        : nextRemaining;
    _service.timerGeneration++;
    _scheduleCountdownTicks();
    if (nextRemaining > const Duration(seconds: 30)) {
      _setFadeMultiplier(1.0);
    }
    _changed();
    unawaited(saveRuntime());
    unawaited(syncNativeAlarms());
  }

  bool get hasPendingDraftUpdate => _pendingDraftUpdate != null;

  void setTimerDraft(
    TimerMode mode,
    Duration duration, {
    bool coalesce = false,
  }) {
    final normalizedDuration = duration > Duration.zero
        ? duration
        : const Duration(minutes: 30);
    if (_service.timerDraftMode == mode &&
        _service.timerDraftDuration == normalizedDuration) {
      if (!coalesce) unawaited(flushTimerDraft());
      return;
    }
    _service.timerDraftMode = mode;
    _service.timerDraftDuration = normalizedDuration;
    _cancelPendingDraftUpdate();
    if (coalesce) {
      _pendingDraftUpdate = Timer(const Duration(milliseconds: 160), () {
        unawaited(flushTimerDraft());
      });
      return;
    }
    _changed();
    unawaited(saveSettings());
  }

  Future<void> flushTimerDraft() async {
    if (_pendingDraftUpdate == null) return;
    _cancelPendingDraftUpdate();
    _changed();
    await saveSettings();
  }

  void _cancelPendingDraftUpdate() {
    _pendingDraftUpdate?.cancel();
    _pendingDraftUpdate = null;
  }

  bool get stopAfterCurrentTrack => _service.stopAfterCurrentTrack;

  void setStopAfterCurrentTrack(bool enabled) {
    if (_service.stopAfterCurrentTrack == enabled) return;
    _service.stopAfterCurrentTrack = enabled;
    if (!enabled) {
      _clearTrackEndTargets();
      if (!_service.timerActive && _service.timerRemaining == Duration.zero) {
        _completeTrackEndWait();
        return;
      }
    }
    _setFadeMultiplier(1.0);
    _changed();
    unawaited(saveRuntime());
    unawaited(syncNativeAlarms());
  }

  void _syncTrackEndBackgroundProgress() {
    final required = _trackEndTargets.isNotEmpty;
    if (_trackEndBackgroundProgressActive == required) return;
    _trackEndBackgroundProgressActive = required;
    _onBackgroundProgressRequirementChanged(required);
  }

  void _clearTrackEndTargets() {
    if (_trackEndTargets.isEmpty) return;
    final previousTargets = _trackEndTargets.keys.toList();
    for (final id in previousTargets) {
      _restoreTrackEndFade(id);
    }
    _trackEndTargets.clear();
    _armedTrackEndTargets.clear();
    _syncTrackEndBackgroundProgress();
    _queueTrackStops(previousTargets, false, ++_trackEndGeneration);
    _cancelPendingTrackEndFade();
  }

  Future<void> get pendingTrackStopSync =>
      _trackEndSync ?? Future<void>.value();

  bool stopsAfterCurrentTrack(String sessionId) =>
      _trackEndTargets.containsKey(sessionId);

  void _queueTrackStops(List<String> ids, bool enabled, int generation) {
    final command = _setNativeTrackStop;
    if (ids.isEmpty) return;
    _trackEndSync = pendingTrackStopSync.then((_) async {
      for (final id in ids) {
        if (enabled &&
            (generation != _trackEndGeneration ||
                !_trackEndTargets.containsKey(id))) {
          continue;
        }
        final session = _sessions()
            .where((session) => session.id == id)
            .firstOrNull;
        if (enabled &&
            session != null &&
            (session.isLoading || session.pendingNativeTrackPath != null)) {
          continue;
        }
        var success = false;
        try {
          success = await command(id, enabled);
        } catch (error, stackTrace) {
          AppLogService.error(
            'set_track_stop_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
        if (enabled && generation == _trackEndGeneration) {
          if (success) {
            _armedTrackEndTargets.add(id);
          } else {
            _trackEndTargets.remove(id);
            _restoreTrackEndFade(id);
            _syncTrackEndBackgroundProgress();
          }
        }
      }
      if (enabled && generation == _trackEndGeneration) {
        if (_trackEndTargets.isEmpty) {
          _finishTrackEndWait();
        } else {
          reconcileTrackStopTargets();
        }
      }
    });
  }

  void reconcileTrackStopTargets() {
    if (_trackEndTargets.isEmpty) return;
    final sessions = {for (final session in _sessions()) session.id: session};
    for (final entry in _trackEndTargets.entries.toList()) {
      final session = sessions[entry.key];
      if (session != null &&
          session.playbackRequested &&
          !_armedTrackEndTargets.contains(entry.key)) {
        _trackEndTargets[entry.key] = session.currentTrackPath;
        continue;
      }
      if (session == null ||
          !session.playbackRequested ||
          session.currentTrackPath != entry.value ||
          (_armedTrackEndTargets.contains(entry.key) &&
              !session.nativeStopAfterCurrentTrack)) {
        if (session != null &&
            session.completedByTrackStop &&
            session.currentTrackPath == entry.value &&
            !_service.pausedByTimerSessionIds.contains(entry.key)) {
          _service.pausedByTimerSessionIds.add(entry.key);
        }
        _trackEndTargets.remove(entry.key);
        _armedTrackEndTargets.remove(entry.key);
        _restoreTrackEndFade(entry.key);
        _queueTrackStops([entry.key], false, _trackEndGeneration);
      }
    }
    _syncTrackEndBackgroundProgress();
    if (_trackEndTargets.isEmpty) _finishTrackEndWait();
  }

  Future<void> armTrackStopBeforePlayback(PlaybackSession session) async {
    if (!stopsAfterCurrentTrack(session.id) ||
        _armedTrackEndTargets.contains(session.id)) {
      return;
    }
    _trackEndTargets[session.id] = session.currentTrackPath;
    _syncTrackEndBackgroundProgress();
    _queueTrackStops([session.id], true, _trackEndGeneration);
    await pendingTrackStopSync;
  }

  Future<void> releaseTrackStopTarget(String sessionId) async {
    if (!_trackEndTargets.containsKey(sessionId)) return;
    _trackEndTargets.remove(sessionId);
    _armedTrackEndTargets.remove(sessionId);
    _restoreTrackEndFade(sessionId);
    _syncTrackEndBackgroundProgress();
    _queueTrackStops([sessionId], false, _trackEndGeneration);
    if (_trackEndTargets.isEmpty) _finishTrackEndWait();
    await pendingTrackStopSync;
  }

  Future<void> clearTimerPauseForManualStop(String sessionId) async {
    await releaseTrackStopTarget(sessionId);
    await clearTimerPauseForManualPlayback(sessionId);
    _restoredCountdownSessions.remove(sessionId);
  }

  void applyTrackEndFade(String sessionId, double multiplier) {
    if (!stopsAfterCurrentTrack(sessionId)) return;
    if (multiplier >= 1) {
      _restoreTrackEndFade(sessionId);
      return;
    }
    final previous = _trackEndFades[sessionId] ?? 1.0;
    if (previous == multiplier) return;
    _trackEndFades[sessionId] = multiplier;
    if (math.min(_fadeMultiplier, previous) ==
        math.min(_fadeMultiplier, multiplier)) {
      return;
    }
    if (multiplier == 0) {
      _pendingTrackEndFades.remove(sessionId);
      _applySessionFadeMultiplier(sessionId, 0);
      return;
    }
    _pendingTrackEndFades.add(sessionId);
    // Windows position events arrive every 32 ms. Coalesce intermediate
    // multipliers before they enter the serialized native command lane.
    final interval = _isWindows
        ? const Duration(milliseconds: 80)
        : Duration.zero;
    _trackEndFadeTimer ??= Timer(interval, () {
      _trackEndFadeTimer = null;
      final changed = _pendingTrackEndFades.toList();
      _pendingTrackEndFades.clear();
      for (final id in changed) {
        final fade = _trackEndFades[id];
        if (fade != null) {
          _applySessionFadeMultiplier(id, math.min(_fadeMultiplier, fade));
        }
      }
    });
  }

  void _cancelPendingTrackEndFade() {
    _trackEndFadeTimer?.cancel();
    _trackEndFadeTimer = null;
    _pendingTrackEndFades.clear();
  }

  double _effectiveSessionFade(String sessionId) {
    var effective = _fadeMultiplier;
    final trackEndFade = _trackEndFades[sessionId];
    if (trackEndFade != null) {
      effective = math.min(effective, trackEndFade);
    }
    if (_resumeFadeSessionIds.contains(sessionId)) {
      effective = math.min(effective, _resumeFadeMultiplier);
    }
    return effective;
  }

  void _restoreTrackEndFade(String sessionId) {
    _pendingTrackEndFades.remove(sessionId);
    if (_trackEndFades.remove(sessionId) != null) {
      _applySessionFadeMultiplier(sessionId, _effectiveSessionFade(sessionId));
    }
  }

  void _setFadeMultiplier(double multiplier) {
    _cancelPendingTrackEndFade();
    _fadeMultiplier = multiplier;
    _applyFadeMultiplier(multiplier);
    final overridden = <String>{..._trackEndFades.keys, ..._resumeFadeSessionIds};
    for (final sessionId in overridden) {
      _applySessionFadeMultiplier(sessionId, _effectiveSessionFade(sessionId));
    }
  }

  void setAutoResume(bool enabled, int hour, int minute) {
    _cancelPendingDraftUpdate();
    _autoResumeSettingsRevision++;
    _service.autoResumeEnabled = enabled;
    _service.autoResumeHour = hour;
    _service.autoResumeMinute = minute;
    if (!enabled) {
      _service.autoResumeTimer?.cancel();
      _service.autoResumeTimer = null;
      _service.autoResumeAt = null;
    } else if (_service.pausedByTimerSessionIds.isNotEmpty &&
        !(stopAfterCurrentTrack && _service.timerRemaining == Duration.zero)) {
      scheduleAutoResumeTimer(
        _runtimeCalculator.nextClockTime(
          now: DateTime.now(),
          hour: hour,
          minute: minute,
        ),
      );
    }
    _changed();
    unawaited(saveSettings());
    unawaited(saveRuntime());
    unawaited(syncNativeAlarms());
  }

  void retryOverdueAutoResume() {
    final autoResumeAt = _service.autoResumeAt;
    if (autoResumeAt == null || _service.pausedByTimerSessionIds.isEmpty) {
      return;
    }
    if (autoResumeAt.isAfter(DateTime.now())) {
      scheduleAutoResumeTimer(autoResumeAt);
      _changed();
      unawaited(saveRuntime());
      unawaited(syncNativeAlarms());
      return;
    }
    _service.autoResumeTimer?.cancel();
    _service.autoResumeTimer = null;
    unawaited(_handleAutoResumeOnPlatform(_service.timerGeneration));
  }

  void maybeStartTriggerCountdown() {
    if (_service.timerMode != TimerMode.trigger ||
        _service.timerDuration == null ||
        _service.timerActive ||
        !_service.timerWaitingForPlayback) {
      return;
    }
    startCountdown();
  }

  void onNativePlaybackStarted() {
    if (_service.timerMode != TimerMode.trigger ||
        _service.timerDuration == null ||
        _service.timerActive ||
        !_service.timerWaitingForPlayback) {
      return;
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      final generation = _service.timerGeneration;
      unawaited(_syncTriggeredCountdownFromNative(generation));
      return;
    }
    maybeStartTriggerCountdown();
  }

  Future<void> _syncTriggeredCountdownFromNative(int generation) async {
    await _pendingNativeAlarmSync;
    if (!_isCurrentGeneration(generation) ||
        !_service.timerWaitingForPlayback ||
        _service.timerActive) {
      return;
    }
    await _loadNativeRuntime(
      expectedGeneration: generation,
      canApply: () => _isCurrentGeneration(generation),
    );
    if (_isCurrentGeneration(generation) &&
        _service.timerWaitingForPlayback &&
        !_service.timerActive) {
      maybeStartTriggerCountdown();
    }
  }

  /// Releases a session that the completed timer paused when the user starts
  /// it again manually.
  ///
  /// This is completed before issuing the playback command so the native
  /// timer alarm cannot race a user-initiated restart with stale pause state.
  Future<void> clearTimerPauseForManualPlayback(String sessionId) async {
    if (_resumeFadeSessionIds.remove(sessionId)) {
      _applySessionFadeMultiplier(sessionId, _effectiveSessionFade(sessionId));
      if (_resumeFadeSessionIds.isEmpty) {
        _cancelResumeFadeIn(restoreSessions: false);
      }
    }
    final removedPaused = _service.pausedByTimerSessionIds.remove(sessionId);
    final removedRestored = _restoredCountdownSessions.remove(sessionId);
    if (!removedPaused && !removedRestored) return;

    if (removedPaused && _service.pausedByTimerSessionIds.isEmpty) {
      _service.autoResumeTimer?.cancel();
      _service
        ..autoResumeTimer = null
        ..autoResumeAt = null;
      if (!_service.timerActive &&
          !_service.timerWaitingForPlayback &&
          !stopAfterCurrentTrack) {
        resetRuntimeState(clearPausedSessions: false);
      }
    }

    _changed();
    await saveRuntime();
    await syncNativeAlarms();
  }

  void _startResumeFadeIn(Iterable<String> sessionIds) {
    _cancelResumeFadeIn();
    final targets = sessionIds.toSet();
    if (targets.isEmpty) return;
    if (resumeFadeInDuration <= Duration.zero) {
      for (final sessionId in targets) {
        _applySessionFadeMultiplier(
          sessionId,
          _effectiveSessionFade(sessionId),
        );
      }
      return;
    }
    _resumeFadeSessionIds
      ..clear()
      ..addAll(targets);
    _resumeFadeMultiplier = 0.0;
    for (final sessionId in _resumeFadeSessionIds) {
      _applySessionFadeMultiplier(sessionId, _effectiveSessionFade(sessionId));
    }
    final stopwatch = Stopwatch()..start();
    final durationMs = resumeFadeInDuration.inMilliseconds;
    const interval = Duration(milliseconds: 100);

    _resumeFadeTimer = Timer.periodic(interval, (timer) {
      final elapsed = stopwatch.elapsedMilliseconds;
      if (elapsed >= durationMs || _resumeFadeSessionIds.isEmpty) {
        timer.cancel();
        _resumeFadeTimer = null;
        final completed = _resumeFadeSessionIds.toList(growable: false);
        _resumeFadeSessionIds.clear();
        _resumeFadeMultiplier = 1.0;
        for (final sessionId in completed) {
          _applySessionFadeMultiplier(
            sessionId,
            _effectiveSessionFade(sessionId),
          );
        }
      } else {
        _resumeFadeMultiplier = (elapsed / durationMs).clamp(0.0, 1.0);
        for (final sessionId in _resumeFadeSessionIds) {
          _applySessionFadeMultiplier(
            sessionId,
            _effectiveSessionFade(sessionId),
          );
        }
      }
    });
  }

  void _cancelResumeFadeIn({bool restoreSessions = true}) {
    _resumeFadeTimer?.cancel();
    _resumeFadeTimer = null;
    final fading = _resumeFadeSessionIds.toList(growable: false);
    _resumeFadeSessionIds.clear();
    _resumeFadeMultiplier = 1.0;
    if (restoreSessions) {
      for (final sessionId in fading) {
        _applySessionFadeMultiplier(
          sessionId,
          _effectiveSessionFade(sessionId),
        );
      }
    }
  }

  void resetRuntimeState({
    bool clearPausedSessions = true,
    bool restoreFadeMultiplier = true,
  }) {
    _clearTrackEndTargets();
    _cancelResumeFadeIn(restoreSessions: restoreFadeMultiplier);
    _restoredCountdownSessions.clear();
    _service.timerGeneration++;
    _service.countdownTimer?.cancel();
    _service.countdownTimer = null;
    _service.timerMode = null;
    _service.timerDuration = null;
    _service.timerActive = false;
    _service.timerRemaining = null;
    _service.timerEndsAt = null;
    _service.timerWaitingForPlayback = false;
    _service.autoResumeTimer?.cancel();
    _service.autoResumeTimer = null;
    _service.autoResumeAt = null;
    if (clearPausedSessions) {
      _service.pausedByTimerSessionIds.clear();
    }
    _service.stopAfterCurrentTrack = false;
    if (restoreFadeMultiplier) {
      _setFadeMultiplier(1.0);
    }
  }

  Future<void> resetPersistedState() async {
    _cancelPendingDraftUpdate();
    _cachedPreferences = null;
    resetRuntimeState();
    _service
      ..timerDraftMode = TimerMode.manual
      ..timerDraftDuration = const Duration(minutes: 30)
      ..autoResumeEnabled = false
      ..autoResumeHour = 7
      ..autoResumeMinute = 0;
  }

  void scheduleAutoResumeTimer(DateTime target) {
    _service.autoResumeTimer?.cancel();
    _service.autoResumeAt = target;
    final delay = target.difference(DateTime.now());
    if (delay <= Duration.zero) {
      _service.autoResumeTimer = null;
      unawaited(_handleAutoResumeOnPlatform(_service.timerGeneration));
      return;
    }
    _service.autoResumeTimer = Timer(delay, () {
      _service.autoResumeTimer = null;
      unawaited(_handleAutoResumeOnPlatform(_service.timerGeneration));
    });
  }

  void setBackgroundMode(bool background) {
    if (_backgroundMode == background) return;
    _backgroundMode = background;
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (background) {
      // Android AlarmManager owns timer expiry in background; avoid waking the
      // Dart isolate every second while screen-off or cached.
      _service.countdownTimer?.cancel();
      _service.countdownTimer = null;
    } else if (_service.timerActive && _service.timerEndsAt != null) {
      _scheduleCountdownTicks();
      _tickCountdown();
    }
  }

  void restoreCountdownTimer() {
    if (_service.timerEndsAt == null) return;
    _setFadeMultiplier(1.0);
    _scheduleCountdownTicks();
  }

  void _scheduleCountdownTicks() {
    final generation = _service.timerGeneration;
    _service.countdownTimer?.cancel();
    if (_backgroundMode && defaultTargetPlatform == TargetPlatform.android) {
      _service.countdownTimer = null;
      return;
    }
    _service.countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (generation != _service.timerGeneration) return;
      _tickCountdown();
    });
  }

  Future<void> _handleTimerExpiredOnPlatform(int generation) async {
    if (_isWindows) {
      // Task Scheduler can wake the app, but this runtime owns the pause.
      await _applyLocalTimerExpiryFallback(generation);
      return;
    }
    await _pendingNativeAlarmSync;
    if (!_isCurrentGeneration(generation)) return;
    final result = await _executeTimerAction(
      powerPlatformService.executeTimerExpiredNow,
      generation,
    );
    if (!_isCurrentGeneration(generation)) {
      return;
    }
    if (result == TimerExecutionResult.stale) {
      // A missing native runtime means the alarm was never synchronized (or
      // was cleared by the OS). Keep the user-visible timer semantics by
      // applying the local fallback, while honoring a native completion marker
      // or stale generation so already-executed alarms never re-pause playback.
      final nativeRuntime = await _loadNativeRuntime(
        expectedGeneration: generation,
      );
      if (nativeRuntime == NativeTimerRuntimeLoadResult.completed) {
        if (_isCurrentGeneration(generation)) {
          _maybeResetTimerAfterExpiry();
          _changed();
          unawaited(saveRuntime());
        }
        return;
      }
      if (nativeRuntime == NativeTimerRuntimeLoadResult.empty ||
          nativeRuntime == NativeTimerRuntimeLoadResult.failed) {
        await _applyLocalTimerExpiryFallback(generation);
      }
      return;
    }
    if (result == TimerExecutionResult.failed) {
      await _applyLocalTimerExpiryFallback(generation);
      return;
    }
    final nativeRuntime = await _loadNativeRuntime(
      expectedGeneration: generation,
    );
    if (!_isCurrentGeneration(generation) ||
        nativeRuntime == NativeTimerRuntimeLoadResult.stale) {
      return;
    }
    if (!stopAfterCurrentTrack ||
        nativeRuntime == NativeTimerRuntimeLoadResult.empty) {
      _maybeResetTimerAfterExpiry();
    }
    _changed();
    unawaited(saveRuntime());
  }

  Future<void> _applyLocalTimerExpiryFallback(int generation) async {
    if (!_isCurrentGeneration(generation)) return;
    if (stopAfterCurrentTrack) {
      _restoredCountdownSessions.clear();
      _service.pausedByTimerSessionIds.clear();
      for (final session in _sessions()) {
        if (session.playbackRequested) {
          _trackEndTargets[session.id] = session.currentTrackPath;
        }
      }
      if (_trackEndTargets.isEmpty) {
        _syncTrackEndBackgroundProgress();
        _finishTrackEndWait();
      } else {
        _syncTrackEndBackgroundProgress();
        _queueTrackStops(
          _trackEndTargets.keys.toList(),
          true,
          _trackEndGeneration,
        );
        unawaited(syncNativeAlarms());
      }
      return;
    }
    final sessions = _sessions().toList(growable: false);
    final requestedSessions = sessions
        .where((session) => session.playbackRequested)
        .toList(growable: false);
    final pausedSessions = <String, PlaybackSession>{};
    if (_isWindows) {
      for (final session in sessions) {
        if (_restoredCountdownSessions.contains(session.id)) {
          pausedSessions[session.id] = session;
        }
      }
      _restoredCountdownSessions.clear();
    }
    for (final session in requestedSessions) {
      if (!_isCurrentGeneration(generation)) return;
      if (await _pauseSession(session)) {
        if (!_isCurrentGeneration(generation)) return;
        pausedSessions[session.id] = session;
      }
    }
    if (!_isCurrentGeneration(generation)) return;
    // Earlier pauses can be removed or manually restarted while a later one
    // is still awaiting native confirmation.
    final currentSessions = _sessions().toSet();
    pausedSessions.removeWhere(
      (_, session) =>
          !currentSessions.contains(session) || session.playbackRequested,
    );
    _service.pausedByTimerSessionIds
      ..clear()
      ..addAll(pausedSessions.keys);
    if (_service.autoResumeEnabled &&
        _service.pausedByTimerSessionIds.isNotEmpty) {
      scheduleAutoResumeTimer(
        _runtimeCalculator.nextClockTime(
          now: DateTime.now(),
          hour: _service.autoResumeHour,
          minute: _service.autoResumeMinute,
        ),
      );
    }
    _maybeResetTimerAfterExpiry();
    final currentGeneration = _service.timerGeneration;
    _changed();
    await saveRuntime();
    if (!_isCurrentGeneration(currentGeneration)) return;
    await syncNativeAlarms();
  }

  void _maybeResetTimerAfterExpiry() {
    _setFadeMultiplier(1.0);
    if (_service.autoResumeAt != null ||
        _service.pausedByTimerSessionIds.isNotEmpty &&
            _service.autoResumeEnabled) {
      return;
    }
    resetRuntimeState();
  }

  void _finishTrackEndWait() {
    if (!stopAfterCurrentTrack || _service.timerRemaining != Duration.zero) {
      return;
    }
    _service.stopAfterCurrentTrack = false;
    _completeTrackEndWait();
  }

  void _completeTrackEndWait() {
    if (_service.autoResumeEnabled &&
        _service.pausedByTimerSessionIds.isNotEmpty) {
      scheduleAutoResumeTimer(
        _runtimeCalculator.nextClockTime(
          now: DateTime.now(),
          hour: _service.autoResumeHour,
          minute: _service.autoResumeMinute,
        ),
      );
    }
    _maybeResetTimerAfterExpiry();
    _changed();
    unawaited(saveRuntime());
    unawaited(syncNativeAlarms());
  }

  Future<bool> _reconcileAutoResumeCompletion() async {
    final read = _hasCompletedAutoResume;
    final deadline = _service.autoResumeAt?.millisecondsSinceEpoch;
    if (read == null ||
        deadline == null ||
        defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    final generation = _service.timerGeneration;
    final completed = await read(generation, deadline);
    if (!_isCurrentGeneration(generation) ||
        _service.autoResumeAt?.millisecondsSinceEpoch != deadline) {
      return true;
    }
    // An unavailable marker read cannot authorize a second local play.
    if (completed == null) {
      AppLogService.warning('auto_resume_completion_unavailable');
      return deadline <= DateTime.now().millisecondsSinceEpoch;
    }
    if (!completed) return false;
    resetRuntimeState(restoreFadeMultiplier: false);
    _changed();
    await saveRuntime();
    return true;
  }

  Future<void> _handleAutoResumeOnPlatform(int generation) async {
    final deadline = _service.autoResumeAt?.millisecondsSinceEpoch;
    if (deadline == null || !_isCurrentGeneration(generation)) return;
    final occurrence = (generation, deadline);
    // A native runtime read can retry the same overdue deadline while it is
    // being reconciled. Let the original execution finish without waiting on it.
    if (!_activeAutoResumes.add(occurrence)) return;
    int? currentDeadline = deadline;
    bool isCurrent() =>
        _isCurrentGeneration(generation) &&
        _service.autoResumeAt?.millisecondsSinceEpoch == currentDeadline;
    try {
      final result = await _executeTimerAction(
        powerPlatformService.executeAutoResumeNow,
        generation,
      );
      if (!isCurrent()) return;
      if (result == TimerExecutionResult.failed) {
        await _resumeTimerPausedSessions(generation, isCurrent: isCurrent);
        return;
      }
      final nativeRuntime = await _loadNativeRuntime(
        expectedGeneration: generation,
        canApply: isCurrent,
        onAutoResumeRestored: (deadline) => currentDeadline = deadline,
      );
      if (!isCurrent() || nativeRuntime == NativeTimerRuntimeLoadResult.stale) {
        return;
      }
      if (result == TimerExecutionResult.stale) {
        if (nativeRuntime == NativeTimerRuntimeLoadResult.empty ||
            nativeRuntime == NativeTimerRuntimeLoadResult.failed) {
          await _resumeTimerPausedSessions(generation, isCurrent: isCurrent);
        }
        return;
      }
      if (nativeRuntime == NativeTimerRuntimeLoadResult.loaded &&
          _service.autoResumeAt?.isAfter(DateTime.now()) == true &&
          _service.pausedByTimerSessionIds.isNotEmpty) {
        return;
      }
      resetRuntimeState(restoreFadeMultiplier: false);
      _changed();
      unawaited(saveRuntime());
    } finally {
      _activeAutoResumes.remove(occurrence);
    }
  }

  Future<TimerExecutionResult> _executeTimerAction(
    Future<TimerExecutionResult> Function(int generation) action,
    int generation,
  ) async {
    try {
      return await action(generation);
    } catch (error, stackTrace) {
      AppLogService.error(
        'execute_timer_action_failed',
        error: error,
        stackTrace: stackTrace,
      );
      return TimerExecutionResult.failed;
    }
  }

  Future<void> _resumeTimerPausedSessions(
    int generation, {
    required bool Function() isCurrent,
  }) async {
    if (await _reconcileAutoResumeCompletion() || !isCurrent()) return;
    if (!await _activateAudioSession()) {
      if (!isCurrent()) return;
      _changed();
      await saveRuntime();
      if (!isCurrent()) return;
      await syncNativeAlarms();
      return;
    }
    if (!isCurrent()) return;
    final sessions = _sessions().toList(growable: false);
    final resumableSessions = sessions
        .where(
          (session) => _service.pausedByTimerSessionIds.contains(session.id),
        )
        .toList(growable: false);
    if (resumableSessions.isEmpty) {
      _service.pausedByTimerSessionIds.clear();
      _changed();
      await saveRuntime();
      if (!isCurrent()) return;
      await syncNativeAlarms();
      return;
    }
    _cancelResumeFadeIn();
    final resumedSessionIds = <String>[];
    final mutedSessionIds = <String>{};
    for (final session in resumableSessions) {
      if (!_service.pausedByTimerSessionIds.contains(session.id)) continue;
      mutedSessionIds.add(session.id);
      _applySessionFadeMultiplier(session.id, 0.0);
      var resumed = false;
      try {
        resumed = await _resumeSession(session);
      } catch (error, stackTrace) {
        AppLogService.error(
          'timer_session_resume_failed sessionId=${session.id}',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!isCurrent()) {
        if (resumed) {
          resumedSessionIds.add(session.id);
        }
        if (_isCurrentGeneration(generation) && !_service.timerActive) {
          // The command in flight may already have started with volume zero.
          _service.pausedByTimerSessionIds.removeWhere(
            resumedSessionIds.contains,
          );
          if (_service.pausedByTimerSessionIds.isEmpty) {
            _service.autoResumeTimer?.cancel();
            _service.autoResumeTimer = null;
            _service.autoResumeAt = null;
          }
          _changed();
          unawaited(saveRuntime());
          unawaited(syncNativeAlarms());
        }
        for (final sessionId in mutedSessionIds) {
          _applySessionFadeMultiplier(
            sessionId,
            _effectiveSessionFade(sessionId),
          );
        }
        return;
      }
      if (resumed) {
        resumedSessionIds.add(session.id);
        _service.pausedByTimerSessionIds.remove(session.id);
      } else {
        _applySessionFadeMultiplier(
          session.id,
          _effectiveSessionFade(session.id),
        );
      }
    }
    final sessionIds = sessions.map((session) => session.id).toSet();
    _service.pausedByTimerSessionIds.removeWhere(
      (sessionId) => !sessionIds.contains(sessionId),
    );
    if (_service.pausedByTimerSessionIds.isEmpty) {
      _service.autoResumeAt = null;
      resetRuntimeState(
        clearPausedSessions: false,
        restoreFadeMultiplier: false,
      );
    } else {
      _service.autoResumeTimer?.cancel();
      _service.autoResumeTimer = null;
    }
    final currentGeneration = _service.timerGeneration;
    if (resumedSessionIds.isNotEmpty) {
      _startResumeFadeIn(resumedSessionIds);
    }
    _changed();
    await saveRuntime();
    if (!_isCurrentGeneration(currentGeneration)) return;
    await syncNativeAlarms();
  }

  Future<void> syncRuntimeFromNative({
    bool onlyCurrentGeneration = false,
  }) async {
    final generation = _service.timerGeneration;
    final settingsRevision = _autoResumeSettingsRevision;
    bool isCurrent() =>
        _isCurrentGeneration(generation) &&
        _autoResumeSettingsRevision == settingsRevision;

    if (defaultTargetPlatform == TargetPlatform.android) {
      await _pendingNativeAlarmSync;
      if (!isCurrent()) return;
    }
    final result = await _loadNativeRuntime(
      expectedGeneration: onlyCurrentGeneration ? generation : null,
      canApply: isCurrent,
    );
    if (!isCurrent() || result == NativeTimerRuntimeLoadResult.loaded) return;
    if (await _reconcileAutoResumeCompletion()) return;
    if (result == NativeTimerRuntimeLoadResult.completed && isCurrent()) {
      resetRuntimeState();
      _changed();
      await saveRuntime();
      return;
    }
    if (result == NativeTimerRuntimeLoadResult.empty &&
        isCurrent() &&
        _service.stopAfterCurrentTrack &&
        _service.timerRemaining == Duration.zero &&
        _trackEndTargets.isEmpty &&
        defaultTargetPlatform == TargetPlatform.android) {
      resetRuntimeState();
      _changed();
      await saveRuntime();
    }
  }

  void onNativePlaybackPaused() {
    if (defaultTargetPlatform == TargetPlatform.android &&
        stopAfterCurrentTrack &&
        _service.timerRemaining == Duration.zero &&
        _trackEndTargets.isEmpty) {
      unawaited(syncRuntimeFromNative(onlyCurrentGeneration: true));
    }
  }

  bool _isCurrentGeneration(int generation) =>
      generation == _service.timerGeneration;

  void _cancelTimerInternal() {
    _cancelResumeFadeIn();
    _setFadeMultiplier(1.0);
    _restoredCountdownSessions.clear();
    _service.timerGeneration++;
    _service.countdownTimer?.cancel();
    _service.countdownTimer = null;
    _service.timerEndsAt = null;
    _service.autoResumeTimer?.cancel();
    _service.autoResumeTimer = null;
    _service.autoResumeAt = null;
    _service.timerActive = false;
    _service.timerWaitingForPlayback = false;
  }

  static const List<int> fadeOutDurationOptionsSeconds = <int>[30, 60, 180, 300];

  /// Smooth cosine-power sleep fade curve so loudness drops gently without
  /// staying flat early and plunging abruptly in the final few seconds.
  static double sleepFadeOutMultiplier(double remainingFraction) {
    final clamped = remainingFraction.clamp(0.0, 1.0);
    final cosine = 0.5 * (1.0 - math.cos(math.pi * clamped));
    return math.pow(cosine, 1.35).toDouble().clamp(0.0, 1.0);
  }

  int _fadeOutDurationSeconds = 30;
  int get fadeOutDurationSeconds => _fadeOutDurationSeconds;

  void setFadeOutDurationSeconds(int seconds) {
    final clamped = seconds.clamp(10, 600);
    if (_fadeOutDurationSeconds == clamped) return;
    _fadeOutDurationSeconds = clamped;
    final duration = _service.timerDuration;
    final remaining = _service.timerRemaining;
    if (_service.timerActive &&
        duration != null &&
        remaining != null &&
        !stopAfterCurrentTrack) {
      final fadeDurationMs = math.min(
        _fadeOutDurationSeconds * 1000,
        duration.inMilliseconds ~/ 2,
      );
      if (fadeDurationMs <= 0 || remaining.inMilliseconds > fadeDurationMs) {
        _setFadeMultiplier(1.0);
      } else {
        final fraction = (remaining.inMilliseconds / fadeDurationMs.toDouble())
            .clamp(0.0, 1.0);
        _setFadeMultiplier(sleepFadeOutMultiplier(fraction));
      }
    }
  }

  void _tickCountdown() {
    final tick = _runtimeCalculator.countdownTick(
      active: _service.timerActive,
      endsAt: _service.timerEndsAt,
      now: DateTime.now(),
      currentRemaining: _service.timerRemaining,
    );
    if (tick.expired) {
      _service.timerRemaining = tick.remaining;
      if (!stopAfterCurrentTrack) _setFadeMultiplier(0.0);
      _changed();
      _expireTimer();
      return;
    }
    if (!tick.changed) return;
    _service.timerRemaining = tick.remaining;
    final duration = _service.timerDuration;
    if (duration != null && !stopAfterCurrentTrack) {
      final remainingMs = _service.timerRemaining!.inMilliseconds;
      final configuredFadeMs = _fadeOutDurationSeconds * 1000;
      final fadeDurationMs = math.min(
        configuredFadeMs,
        duration.inMilliseconds ~/ 2,
      );
      if (fadeDurationMs > 0 && remainingMs <= fadeDurationMs) {
        final fraction = (remainingMs / fadeDurationMs.toDouble()).clamp(
          0.0,
          1.0,
        );
        _setFadeMultiplier(sleepFadeOutMultiplier(fraction));
      }
    }
    _changed();
  }

  void _expireTimer() {
    final generation = _service.timerGeneration;
    _service.timerActive = false;
    _service.countdownTimer?.cancel();
    _service.countdownTimer = null;
    _service.timerEndsAt = null;
    _service.timerWaitingForPlayback = false;
    _service.timerRemaining = Duration.zero;
    _service.autoResumeTimer?.cancel();
    _service.autoResumeTimer = null;
    _changed();
    unawaited(_handleTimerExpiredOnPlatform(generation));
  }

  void _changed() => _onStateChanged();

  Future<void> dispose() async {
    _service.timerGeneration++;
    _service.countdownTimer?.cancel();
    _service.autoResumeTimer?.cancel();
    _clearTrackEndTargets();
    _cancelPendingTrackEndFade();
    _cancelResumeFadeIn();
    await flushTimerDraft();
    if (_trackEndSync != null) await pendingTrackStopSync;
    await _pendingNativeAlarmSync;
    await _service.dispose();
  }
}

void _noop() {}
void _noopBool(bool _) {}
void _noopFade(double _) {}
void _noopSessionFade(String _, double _) {}
Iterable<PlaybackSession> _emptySessions() => const <PlaybackSession>[];
Future<bool> _falseSession(PlaybackSession _) async => false;
Future<bool> _falseAsync() async => false;
Future<void> _noopSessionPersistence(String _) async {}
Future<bool> _noopTrackStop(String _, bool _) async => true;

part of 'playback_facade.dart';

extension PlaybackEffectsCoordinator on PlaybackFacade {
  Future<bool> setSessionVolume(
    String sessionId,
    double volume, {
    bool persist = true,
    bool notify = true,
    bool force = false,
  }) async {
    final session = _service.sessions[sessionId];
    if (session == null || !isRegisteredSession(session)) return false;
    final nextVolume = volume.clamp(0.0, PlaybackFacade.maxSessionVolume);
    final changed = (session.volume - nextVolume).abs() >= 0.001;
    if (!force &&
        !changed &&
        session.pendingVolume == null &&
        session.volumeCommandCompletion == null) {
      if (persist) await flushSessionStatePersistence(sessionId: session.id);
      return true;
    }
    session.confirmedVolume ??= session.volume;
    session.volumeCommandGeneration++;
    session.volume = nextVolume;
    session.pendingVolume = nextVolume;
    if (changed && notify) _notifySessionStateChanged(session);
    if (session.volumeCommandCompletion == null &&
        session.loadedPath == null &&
        !session.effectivePlaying) {
      session.pendingVolume = null;
      session.confirmedVolume = nextVolume;
      if (persist) await flushSessionStatePersistence(sessionId: session.id);
      return true;
    }

    // Coalesce rapid updates while a native write is in flight so intermediate
    // superseded values are dropped and only the latest target is dispatched.
    session
      ..queuedVolume = nextVolume
      ..queuedVolumePersist = session.queuedVolumePersist || persist
      ..queuedVolumeNotify = session.queuedVolumeNotify || notify;
    final completer = session.queuedVolumeCompleter ??= Completer<bool>();
    if (session.volumeCommandCompletion == null) {
      late final Future<void> drain;
      drain = _drainSessionVolumeSync(session).whenComplete(() {
        if (identical(session.volumeCommandCompletion, drain)) {
          session.volumeCommandCompletion = null;
        }
      });
      session.volumeCommandCompletion = drain;
    }
    return completer.future;
  }

  Future<void> _drainSessionVolumeSync(PlaybackSession session) async {
    var needsPersist = false;
    try {
      while (true) {
        final targetVolume = session.queuedVolume;
        final completer = session.queuedVolumeCompleter;
        if (targetVolume == null || completer == null) break;
        final generation = session.volumeCommandGeneration;
        final persist = session.queuedVolumePersist;
        final notify = session.queuedVolumeNotify;
        session
          ..queuedVolume = null
          ..queuedVolumePersist = false
          ..queuedVolumeNotify = false
          ..queuedVolumeCompleter = null;

        if (!isRegisteredSession(session)) {
          if (!completer.isCompleted) completer.complete(false);
          break;
        }

        NativeResult<NativePlaybackSnapshot> response;
        try {
          response = await nativeRepository.setVolume(session.id, targetVolume);
        } catch (error, stackTrace) {
          response = NativeFailure(error.toString(), details: stackTrace);
        }
        if (!isRegisteredSession(session)) {
          if (!completer.isCompleted) completer.complete(false);
          break;
        }
        if (response.isOk) {
          session.confirmedVolume = response.valueOrNull?.volume ?? targetVolume;
          if (persist) needsPersist = true;
        }
        final superseded =
            session.volumeCommandGeneration != generation ||
            session.queuedVolume != null;
        if (superseded) {
          if (!completer.isCompleted) completer.complete(response.isOk);
          continue;
        }
        if (response.isFailure) {
          session.volume = session.confirmedVolume!;
          session.pendingVolume = null;
          if (notify) _notifySessionStateChanged(session);
          _logNativeCommandFailure(
            'setSessionVolume',
            response,
            sessionId: session.id,
          );
          if (needsPersist) {
            needsPersist = false;
            await flushSessionStatePersistence(sessionId: session.id);
          }
          if (!completer.isCompleted) completer.complete(false);
          if (session.queuedVolume == null) break;
          continue;
        }
        final confirmedVolume = session.confirmedVolume!;
        session.pendingVolume = confirmedVolume;
        if ((session.volume - confirmedVolume).abs() >= 0.001) {
          session.volume = confirmedVolume;
          if (notify) _notifySessionStateChanged(session);
        }
        if (needsPersist) {
          needsPersist = false;
          await flushSessionStatePersistence(sessionId: session.id);
        }
        if (!completer.isCompleted) completer.complete(true);
        if (!isRegisteredSession(session)) break;
      }
    } finally {
      final remaining = session.queuedVolumeCompleter;
      session
        ..queuedVolume = null
        ..queuedVolumePersist = false
        ..queuedVolumeNotify = false
        ..queuedVolumeCompleter = null;
      if (remaining != null && !remaining.isCompleted) {
        remaining.complete(false);
      }
    }
  }

  Future<void> setSessionSpeed(
    String sessionId,
    double speed, {
    bool persist = true,
    bool notify = true,
    bool force = false,
  }) async {
    final session = _service.sessions[sessionId];
    if (session == null || !isRegisteredSession(session)) return;
    final nextSpeed = nearestPlaybackSpeed(speed);
    final changed = (session.speed - nextSpeed).abs() >= 0.001;
    if (!force && !changed && session.speedCommandCompletion == null) {
      if (persist) await flushSessionStatePersistence(sessionId: session.id);
      return;
    }
    session.confirmedSpeed ??= session.speed;
    session.speedCommandGeneration++;
    session.speed = nextSpeed;
    session.pendingSpeed = nextSpeed;
    if (changed && notify) _notifySessionSettingsChanged(session);
    if (session.speedCommandCompletion == null &&
        session.loadedPath == null &&
        !session.effectivePlaying) {
      session.pendingSpeed = null;
      session.confirmedSpeed = nextSpeed;
      if (persist) await flushSessionStatePersistence(sessionId: session.id);
      return;
    }

    session
      ..queuedSpeed = nextSpeed
      ..queuedSpeedPersist = session.queuedSpeedPersist || persist
      ..queuedSpeedNotify = session.queuedSpeedNotify || notify;
    final completer = session.queuedSpeedCompleter ??= Completer<void>();
    if (session.speedCommandCompletion == null) {
      late final Future<void> drain;
      drain = _drainSessionSpeedSync(session).whenComplete(() {
        if (identical(session.speedCommandCompletion, drain)) {
          session.speedCommandCompletion = null;
        }
      });
      session.speedCommandCompletion = drain;
    }
    return completer.future;
  }

  Future<void> _drainSessionSpeedSync(PlaybackSession session) async {
    var needsPersist = false;
    try {
      while (true) {
        final targetSpeed = session.queuedSpeed;
        final completer = session.queuedSpeedCompleter;
        if (targetSpeed == null || completer == null) break;
        final generation = session.speedCommandGeneration;
        final persist = session.queuedSpeedPersist;
        final notify = session.queuedSpeedNotify;
        session
          ..queuedSpeed = null
          ..queuedSpeedPersist = false
          ..queuedSpeedNotify = false
          ..queuedSpeedCompleter = null;

        if (!isRegisteredSession(session)) {
          if (!completer.isCompleted) completer.complete();
          break;
        }

        NativeResult<NativePlaybackSnapshot> response;
        try {
          response = await nativeRepository.setSpeed(session.id, targetSpeed);
        } catch (error, stackTrace) {
          response = NativeFailure(error.toString(), details: stackTrace);
        }
        if (!isRegisteredSession(session)) {
          if (!completer.isCompleted) completer.complete();
          break;
        }
        if (response.isOk) {
          session.confirmedSpeed = response.valueOrNull?.speed ?? targetSpeed;
          if (persist) needsPersist = true;
        }
        final superseded =
            session.speedCommandGeneration != generation ||
            session.queuedSpeed != null;
        if (superseded) {
          if (!completer.isCompleted) completer.complete();
          continue;
        }
        if (response.isFailure) {
          session.pendingSpeed = null;
          session.speed = session.confirmedSpeed!;
          AppLogService.warning(
            'PlaybackFacade.setSessionSpeed error: ${response.errorOrNull}',
          );
          if (notify) _notifySessionSettingsChanged(session);
          if (needsPersist) {
            needsPersist = false;
            await flushSessionStatePersistence(sessionId: session.id);
          }
          if (!completer.isCompleted) completer.complete();
          if (session.queuedSpeed == null) break;
          continue;
        }
        final confirmedSpeed = session.confirmedSpeed!;
        session.pendingSpeed = confirmedSpeed;
        if ((session.speed - confirmedSpeed).abs() >= 0.001) {
          session.speed = confirmedSpeed;
          if (notify) _notifySessionSettingsChanged(session);
        }
        if (needsPersist) {
          needsPersist = false;
          await flushSessionStatePersistence(sessionId: session.id);
        }
        if (!completer.isCompleted) completer.complete();
        if (!isRegisteredSession(session)) break;
      }
    } finally {
      final remaining = session.queuedSpeedCompleter;
      session
        ..queuedSpeed = null
        ..queuedSpeedPersist = false
        ..queuedSpeedNotify = false
        ..queuedSpeedCompleter = null;
      if (remaining != null && !remaining.isCompleted) {
        remaining.complete();
      }
    }
  }

  Future<bool> setSessionTemporarySpeed(String sessionId, double? speed) async {
    final session = _service.sessions[sessionId];
    if (session == null || !isRegisteredSession(session)) return false;
    final normalizedSpeed = speed?.clamp(0.25, 3.0).toDouble();
    final previousCommand = session.temporarySpeedCommand;
    Future<bool> send() async {
      if (previousCommand != null) await previousCommand;
      if (!isRegisteredSession(session)) return false;
      if (session.loadedPath == null && !session.effectivePlaying) return true;
      try {
        final response = await nativeRepository.setTemporarySpeed(
          session.id,
          normalizedSpeed,
        );
        if (response.isOk) {
          if (isRegisteredSession(session) &&
              session.temporarySpeed != normalizedSpeed) {
            session.temporarySpeed = normalizedSpeed;
            _notifySessionStateChanged(session);
          }
          return true;
        }
        _logNativeCommandFailure(
          'setSessionTemporarySpeed',
          response,
          sessionId: session.id,
        );
      } catch (error, stackTrace) {
        AppLogService.warning(
          'PlaybackFacade.setSessionTemporarySpeed failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return false;
    }

    // Press and release can overlap while the player acknowledges an earlier
    // gesture. Apply native changes in gesture order across fullscreen routes.
    final command = send();
    session.temporarySpeedCommand = command;
    final ok = await command;
    if (identical(session.temporarySpeedCommand, command)) {
      session.temporarySpeedCommand = null;
    }
    return ok;
  }

  double nearestPlaybackSpeed(double speed) {
    return PlaybackFacade.playbackSpeedOptions.reduce((best, candidate) {
      final bestDistance = (best - speed).abs();
      final candidateDistance = (candidate - speed).abs();
      return candidateDistance < bestDistance ? candidate : best;
    });
  }

  Future<void> setSessionChannelSwap(String sessionId, bool enabled) {
    final session = _service.sessions[sessionId];
    if (session == null) return Future<void>.value();
    if (session.channelSwapEnabled == enabled) {
      return session.audioEffectsSyncFuture ??
          flushSessionStatePersistence(sessionId: session.id);
    }
    return _queueSessionAudioEffectsSync(
      session,
      audioEffects: session.audioEffects,
      channelSwapEnabled: enabled,
      errorLabel: 'setSessionChannelSwap',
    );
  }

  Future<void> setSessionSkipSilence(String sessionId, bool enabled) {
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(skipSilenceEnabled: enabled),
      errorLabel: 'setSessionSkipSilence',
    );
  }

  Future<void> setSessionNoiseReduction(String sessionId, bool enabled) {
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(noiseReductionEnabled: enabled),
      errorLabel: 'setSessionNoiseReduction',
    );
  }

  Future<void> setSessionVolumeNormalization(String sessionId, bool enabled) {
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(volumeNormalizationEnabled: enabled),
      errorLabel: 'setSessionVolumeNormalization',
    );
  }

  Future<void> setSessionSoundField(
    String sessionId, {
    required double panning,
    required double frontBack,
  }) {
    for (final (name, value) in [
      ('panning', panning),
      ('frontBack', frontBack),
    ]) {
      if (!value.isFinite || value < -1 || value > 1) {
        throw ArgumentError.value(value, name, 'Expected a value from -1 to 1');
      }
    }
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(panning: panning, frontBack: frontBack),
      errorLabel: 'setSessionSoundField',
    );
  }

  Future<void> setSessionEqEnabled(String sessionId, bool enabled) {
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(eqEnabled: enabled),
      errorLabel: 'setSessionEqEnabled',
    );
  }

  Future<void> setSessionEqBandLevel(
    String sessionId,
    int frequencyHz,
    double gainDb,
  ) {
    return _updateSessionAudioEffects(sessionId, (state) {
      final levels = Map<int, double>.of(state.eqBandLevels);
      levels[frequencyHz] = _clampEqGainForSession(sessionId, gainDb);
      return state.copyWith(
        eqEnabled: true,
        eqPresetId: null,
        eqBandLevels: levels,
      );
    }, errorLabel: 'setSessionEqBandLevel');
  }

  Future<void> applySessionEqPreset(String sessionId, EqPreset preset) {
    return _updateSessionAudioEffects(sessionId, (state) {
      final isFlatPreset = preset.bandLevels.isEmpty;
      // Native effects map frequencies to device bands; preserve the editor's
      // frequency keys regardless of whether playback has been prepared.
      return state.copyWith(
        eqEnabled: isFlatPreset ? state.eqEnabled : true,
        eqPresetId: preset.id,
        eqBandLevels: {
          for (final entry in preset.bandLevels.entries)
            entry.key: _clampEqGainForSession(sessionId, entry.value),
        },
      );
    }, errorLabel: 'applySessionEqPreset');
  }

  Future<void> setSessionPitch(String sessionId, double pitch) {
    final normalized = pitch.isFinite ? pitch.clamp(0.5, 2.0) : 1.0;
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(pitch: normalized),
      errorLabel: 'setSessionPitch',
    );
  }

  Future<void> setSessionStereoWidth(String sessionId, double stereoWidth) {
    final normalized = stereoWidth.isFinite ? stereoWidth.clamp(0.0, 1.0) : 1.0;
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(stereoWidth: normalized),
      errorLabel: 'setSessionStereoWidth',
    );
  }

  Future<void> setSessionPeakLimiter(String sessionId, bool enabled) {
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(peakLimiterEnabled: enabled),
      errorLabel: 'setSessionPeakLimiter',
    );
  }

  Future<void> setSessionAutoOrbit(
    String sessionId, {
    bool? enabled,
    double? speed,
  }) {
    final normalizedSpeed = speed == null
        ? null
        : (speed.isFinite ? speed.clamp(0.5, 2.0) : 1.0);
    return _updateSessionAudioEffects(
      sessionId,
      (state) => state.copyWith(
        autoOrbitEnabled: enabled ?? state.autoOrbitEnabled,
        autoOrbitSpeed: normalizedSpeed ?? state.autoOrbitSpeed,
      ),
      errorLabel: 'setSessionAutoOrbit',
    );
  }

  Future<void> applySessionAudioEffects(
    String sessionId, {
    required AudioEffectsState audioEffects,
    required bool channelSwapEnabled,
  }) {
    final session = _service.sessions[sessionId];
    if (session == null) return Future<void>.value();
    return _queueSessionAudioEffectsSync(
      session,
      audioEffects: audioEffects,
      channelSwapEnabled: channelSwapEnabled,
      errorLabel: 'applySessionAudioEffects',
    );
  }

  Future<NativeResult<NativePlaybackSnapshot>> _syncSessionAudioEffects(
    PlaybackSession session,
    NativeAudioEffects audioEffects,
  ) async {
    final initialTrackPath = session.currentTrackPath;
    final initialLoadGen = session.loadGeneration;
    final initialCommandGen = session.playbackCommandGeneration;
    final initialTransportId = session.transportCommandId;
    bool isSessionStillCurrent() =>
        identical(_service.sessions[session.id], session) &&
        PathMatcher.equalsNormalized(
          session.currentTrackPath,
          initialTrackPath,
        ) &&
        session.loadGeneration == initialLoadGen &&
        session.playbackCommandGeneration == initialCommandGen &&
        session.transportCommandId == initialTransportId;

    final shouldKeepPlaying = session.effectivePlaying;
    final loadedPath = session.loadedPath;
    final needsPrepare =
        loadedPath == null ||
        !PathMatcher.equalsNormalized(loadedPath, initialTrackPath);
    if (needsPrepare && !shouldKeepPlaying) {
      return const NativeSuccess();
    }
    if (needsPrepare) {
      final commandPort = _commandPort;
      if (commandPort == null) {
        return const NativeFailure('Playback session preparation unavailable.');
      }
      await commandPort.prepareSession(
        session,
        nextPath: initialTrackPath,
        autoPlay: shouldKeepPlaying,
      );
      if (!identical(_service.sessions[session.id], session)) {
        return const NativeFailure(
          'Session removed before audio effects sync.',
        );
      }
      if (!PathMatcher.equalsNormalized(
        session.currentTrackPath,
        initialTrackPath,
      )) {
        return const NativeFailure(
          'Session track changed before audio effects sync.',
        );
      }
      if (session.loadedPath == null) {
        return const NativeFailure(
          'Failed to prepare session before audio effects sync.',
        );
      }
    }
    var response = await nativeRepository.setAudioEffects(
      session.id,
      audioEffects,
    );
    if (response.isOk || needsPrepare || !isSessionStillCurrent()) {
      return response;
    }

    // Re-evaluate current playback intent instead of reusing stale pre-await
    // autoplay state so a concurrent pause, track switch, or session replacement
    // can never be restarted by effects-sync recovery.
    final currentAutoPlay = session.effectivePlaying;
    if (!currentAutoPlay) {
      return response;
    }
    final commandPort = _commandPort;
    if (commandPort == null) return response;
    session.loadedPath = null;
    final prepared = await commandPort.prepareSession(
      session,
      nextPath: initialTrackPath,
      autoPlay: currentAutoPlay,
      showLoading: false,
    );
    if (!prepared ||
        session.loadedPath == null ||
        !identical(_service.sessions[session.id], session) ||
        !PathMatcher.equalsNormalized(
          session.currentTrackPath,
          initialTrackPath,
        )) {
      return response;
    }
    response = await nativeRepository.setAudioEffects(session.id, audioEffects);
    return response;
  }

  Future<void> _updateSessionAudioEffects(
    String sessionId,
    AudioEffectsState Function(AudioEffectsState state) update, {
    required String errorLabel,
  }) {
    final session = _service.sessions[sessionId];
    if (session == null) return Future<void>.value();
    return _queueSessionAudioEffectsSync(
      session,
      audioEffects: update(session.audioEffects),
      channelSwapEnabled: session.channelSwapEnabled,
      errorLabel: errorLabel,
    );
  }

  Future<void> _queueSessionAudioEffectsSync(
    PlaybackSession session, {
    required AudioEffectsState audioEffects,
    required bool channelSwapEnabled,
    required String errorLabel,
  }) {
    if (!session.hasPendingAudioEffectsSync) {
      session.confirmedNativeAudioEffects = NativeAudioEffects(
        state: session.audioEffects,
        channelSwapEnabled: session.channelSwapEnabled,
      );
    }
    session
      ..pendingNativeAudioEffects = NativeAudioEffects(
        state: audioEffects,
        channelSwapEnabled: channelSwapEnabled,
      )
      ..audioEffects = audioEffects
      ..channelSwapEnabled = channelSwapEnabled
      ..audioEffectsSyncRevision += 1
      ..audioEffectsSyncErrorLabel = errorLabel;
    _notifySessionStateChanged(session);

    final activeDrain = session.audioEffectsSyncFuture;
    if (activeDrain != null) return activeDrain;

    final completer = Completer<void>();
    session.audioEffectsSyncFuture = completer.future;
    unawaited(() async {
      try {
        await _drainSessionAudioEffectsSync(session);
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        if (identical(session.audioEffectsSyncFuture, completer.future)) {
          session.audioEffectsSyncFuture = null;
        }
      }
    }());
    return completer.future;
  }

  Future<void> _drainSessionAudioEffectsSync(PlaybackSession session) async {
    while (identical(_service.sessions[session.id], session)) {
      final revision = session.audioEffectsSyncRevision;
      final desiredAudioEffects = session.pendingNativeAudioEffects;
      if (desiredAudioEffects == null) return;
      final errorLabel = session.audioEffectsSyncErrorLabel;

      final response = await _syncSessionAudioEffects(
        session,
        desiredAudioEffects,
      );
      if (!identical(_service.sessions[session.id], session)) return;

      var capabilitiesChanged = false;
      if (response.isOk) {
        final snapshot = response.valueOrNull;
        session.confirmedNativeAudioEffects = NativeAudioEffects(
          state: _resolvedAudioEffects(
            snapshot,
            fallbackAudioEffects: desiredAudioEffects.state,
          ),
          channelSwapEnabled: snapshot?.hasChannelSwapPayload ?? false
              ? snapshot!.channelSwapEnabled
              : desiredAudioEffects.channelSwapEnabled,
        );
        if (snapshot != null &&
            session.eqCapabilities != snapshot.eqCapabilities) {
          session.eqCapabilities = snapshot.eqCapabilities;
          capabilitiesChanged = true;
        }
      } else {
        AppLogService.warning(
          'PlaybackFacade.$errorLabel error: '
          '${response.errorOrNull}',
        );
      }

      if (revision != session.audioEffectsSyncRevision) continue;
      final confirmed = session.confirmedNativeAudioEffects!;
      final effectsChanged =
          capabilitiesChanged ||
          session.audioEffects != confirmed.state ||
          session.channelSwapEnabled != confirmed.channelSwapEnabled;
      if (effectsChanged) {
        session
          ..audioEffects = confirmed.state
          ..channelSwapEnabled = confirmed.channelSwapEnabled;
        _notifySessionStateChanged(session);
      }

      await flushSessionStatePersistence(sessionId: session.id);
      if (!identical(_service.sessions[session.id], session)) return;
      if (revision != session.audioEffectsSyncRevision) continue;
      session.pendingNativeAudioEffects = null;
      return;
    }
  }

  AudioEffectsState _resolvedAudioEffects(
    NativePlaybackSnapshot? snapshot, {
    required AudioEffectsState fallbackAudioEffects,
  }) {
    if (snapshot == null || !snapshot.hasAudioEffectsPayload) {
      return fallbackAudioEffects;
    }
    final shouldKeepFallback =
        fallbackAudioEffects != AudioEffectsState.flat &&
        snapshot.audioEffects == AudioEffectsState.flat;
    return shouldKeepFallback ? fallbackAudioEffects : snapshot.audioEffects;
  }

  double _clampEqGainForSession(String sessionId, double gainDb) {
    final capabilities = _service.sessions[sessionId]?.eqCapabilities;
    if (capabilities == null || !capabilities.supported) {
      return gainDb.clamp(-12.0, 12.0);
    }
    return gainDb.clamp(capabilities.minGainDb, capabilities.maxGainDb);
  }
}

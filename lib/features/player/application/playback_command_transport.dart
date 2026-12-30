part of 'playback_command_coordinator.dart';

extension PlaybackCommandTransport on PlaybackCommandCoordinator {
  bool _isSessionCommandCurrent(
    PlaybackSession session,
    PlaybackCommandToken token,
  ) {
    return _isRegisteredSession(session) &&
        session.playbackCommandGeneration == token.generation &&
        token.isCurrent;
  }

  Future<bool> _startSessionPlayback(
    PlaybackSession session, {
    required bool shouldStartTriggerCountdown,
    bool allowPreparationFallback = true,
    double? initialFadeMultiplier,
  }) async {
    if (!_isRegisteredSession(session)) return false;
    final preparationGeneration = session.loadGeneration;
    final generation = _playbackFacade.nextTransportCommandId();
    final token = _playbackCommandRunner.start(
      sessionId: session.id,
      generation: generation,
      isCurrent: () =>
          _isRegisteredSession(session) &&
          session.loadGeneration == preparationGeneration &&
          session.playbackCommandGeneration == generation,
    );
    _notificationFacade.setFocusedSession(session.id);
    session.beginTransportCommand(commandId: generation, playing: true);
    _notifyPlaybackChanged(session.id);

    unawaited(
      _activateAudioSessionForPlayback().then((activated) {
        if (!activated) {
          AppLogService.warning(
            'PlaybackCommandCoordinator.startSession: audio session activation '
            'returned false; continuing playback attempt.',
          );
        }
      }),
    );

    try {
      if (shouldStartTriggerCountdown) {
        await _timerFacade.clearTimerPauseForManualPlayback(session.id);
        if (!_isSessionCommandCurrent(session, token)) return false;
        await _nativePlaybackRepository.setFadeMultiplier(session.id, 1);
        if (!_isSessionCommandCurrent(session, token)) return false;
      }
      await _timerFacade.armTrackStopBeforePlayback(session);
      if (!_isSessionCommandCurrent(session, token)) return false;

      final atomicFade = _nativePlaybackRepository.supportsInitialPlayFade;
      if (initialFadeMultiplier != null && !atomicFade) {
        final fade = await _nativePlaybackRepository.setFadeMultiplier(
          session.id,
          initialFadeMultiplier,
        );
        if (!_isSessionCommandCurrent(session, token)) return false;
        if (fade.isFailure) {
          if (allowPreparationFallback && session.currentTrackPath.isNotEmpty) {
            session.loadedPath = null;
            return prepareAndPlay(
              session,
              nextPath: session.currentTrackPath,
              shouldStartTriggerCountdown: shouldStartTriggerCountdown,
              initialFadeMultiplier: initialFadeMultiplier,
            );
          }
          session.failTransportCommand(generation);
          _notifyPlaybackChanged(session.id);
          return false;
        }
      }
      final playResult = initialFadeMultiplier == null || !atomicFade
          ? await _nativePlaybackRepository.play(
              session.id,
              transportCommandId: generation,
            )
          : await _nativePlaybackRepository.playWithInitialFade(
              session.id,
              transportCommandId: generation,
              initialFadeMultiplier: initialFadeMultiplier,
            );
      if (!_isSessionCommandCurrent(session, token)) {
        return false;
      }
      if (!playResult.isOk) {
        final errorCode = playResult.errorCodeOrNull;
        final errorMessage = playResult.errorOrNull;
        if (errorCode == audioDeviceDisconnectedCode) {
          session.failTransportCommand(generation);
          _notifyPlaybackChanged(session.id);
          return false;
        }
        if (errorMessage == headphonesRequired) {
          session.failTransportCommand(generation, error: headphonesRequired);
          _notifyPlaybackChanged(session.id);
          return false;
        }
        final isRecoverableFailure =
            allowPreparationFallback && session.currentTrackPath.isNotEmpty;
        if (isRecoverableFailure) {
          AppLogService.warning(
            'PlaybackCommandCoordinator.startSession: native play failed '
            '($errorCode: $errorMessage); re-preparing session ${session.id}.',
          );
          session.loadedPath = null;
          return await prepareAndPlay(
            session,
            nextPath: session.currentTrackPath,
            shouldStartTriggerCountdown: shouldStartTriggerCountdown,
            initialFadeMultiplier: initialFadeMultiplier,
          );
        }
        session.failTransportCommand(generation);
        _notifyPlaybackChanged(session.id);
        return false;
      } else {
        final snapshot = playResult.valueOrNull;
        if (snapshot != null) {
          _handleNativePlaybackSnapshot(snapshot);
        }
      }
    } catch (e, stackTrace) {
      if (!_isSessionCommandCurrent(session, token)) return false;
      if (allowPreparationFallback && session.currentTrackPath.isNotEmpty) {
        AppLogService.warning(
          'PlaybackCommandCoordinator.startSession: native play threw exception; '
          're-preparing session ${session.id}.',
          error: e,
        );
        session.loadedPath = null;
        return await prepareAndPlay(
          session,
          nextPath: session.currentTrackPath,
          shouldStartTriggerCountdown: shouldStartTriggerCountdown,
          initialFadeMultiplier: initialFadeMultiplier,
        );
      }
      if (_isSessionCommandCurrent(session, token)) {
        session.failTransportCommand(generation);
        _notifyPlaybackChanged(session.id);
      }
      AppLogService.error(
        'PlaybackCommandCoordinator.startSession error',
        error: e,
        stackTrace: stackTrace,
      );
      return false;
    }

    if (!_isSessionCommandCurrent(session, token)) {
      return false;
    }
    if (shouldStartTriggerCountdown) {
      _timerFacade.maybeStartTriggerCountdown();
    }
    _playbackFacade.publishSessionActivated(session.id);
    return true;
  }

  Future<bool> _pauseSessionPlayback(PlaybackSession session) async {
    if (!_isRegisteredSession(session)) return false;
    final hadNativeWork =
        session.loadedPath != null ||
        session.pendingNativeTrackPath != null ||
        session.state.playing;
    session.invalidatePreparation();
    final preparationGeneration = session.loadGeneration;
    final generation = _playbackFacade.nextTransportCommandId();
    final token = _playbackCommandRunner.start(
      sessionId: session.id,
      generation: generation,
      isCurrent: () =>
          _isRegisteredSession(session) &&
          session.loadGeneration == preparationGeneration &&
          session.playbackCommandGeneration == generation,
    );
    session.beginTransportCommand(commandId: generation, playing: false);
    _notifyPlaybackChanged(session.id);
    await _timerFacade.clearTimerPauseForManualStop(session.id);
    if (!_isSessionCommandCurrent(session, token)) return false;
    if (!hadNativeWork) {
      session.confirmPaused();
      session.setOptimisticState(processingState: ProcessingState.idle);
      _notifyPlaybackChanged(session.id);
      return true;
    }
    try {
      final pauseResult = await _nativePlaybackRepository.pause(
        session.id,
        transportCommandId: generation,
      );
      if (!_isSessionCommandCurrent(session, token)) return false;
      if (!pauseResult.isOk) {
        session.failTransportCommand(generation);
        _notifyPlaybackChanged(session.id);
        return false;
      }
      final snapshot = pauseResult.valueOrNull;
      if (snapshot != null) {
        _handleNativePlaybackSnapshot(snapshot);
      } else {
        session.loadedPath = null;
        session.setOptimisticState(processingState: ProcessingState.idle);
      }
      session.confirmPaused();
      _notifyPlaybackChanged(session.id);
      return true;
    } catch (error, stackTrace) {
      if (_isSessionCommandCurrent(session, token)) {
        session.failTransportCommand(generation);
        _notifyPlaybackChanged(session.id);
      }
      AppLogService.error(
        'PlaybackCommandCoordinator.pauseSession error',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  String? get preferredSingleSessionId {
    for (final session in activeSessions) {
      if (session.effectivePlaying) return session.id;
    }
    final sessions = activeSessions;
    if (sessions.isEmpty) return null;
    return sessions.first.id;
  }

  Future<void> handleSessionCompleted(String sessionId) async {
    final session = _sessions[sessionId];
    if (session == null || session.completedByTrackStop) return;
    final completionGeneration = session.playbackCommandGeneration;
    final preparationGeneration = session.loadGeneration;
    final nextTarget = _nextPathFor(session, forward: true);
    if (nextTarget == null) {
      session.finishCompletionAdvance(
        commandGeneration: completionGeneration,
        preparationGeneration: preparationGeneration,
      );
      _syncNotificationState();
      return;
    }

    session.beginCompletionAdvance(commandGeneration: completionGeneration);
    _syncNotificationState();

    if (nextTarget.path == session.currentTrackPath &&
        (nextTarget.queueIndex == null ||
            nextTarget.queueIndex == session.currentQueueIndex)) {
      var seekSucceeded = false;
      try {
        final seekResult = await _nativePlaybackRepository.seek(
          session.id,
          Duration.zero,
        );
        if (!_isRegisteredSession(session) ||
            session.playbackCommandGeneration != completionGeneration ||
            !session.isPreparationCurrent(preparationGeneration)) {
          return;
        }
        if (seekResult.isOk) {
          seekSucceeded = true;
          session.setOptimisticPosition(Duration.zero);
        } else {
          AppLogService.warning(
            'PlaybackCommandCoordinator.handleSessionCompleted: '
            'seek to zero failed (${seekResult.errorCodeOrNull}: '
            '${seekResult.errorOrNull}); re-preparing session ${session.id}.',
          );
        }
      } finally {
        if (_isRegisteredSession(session) &&
            session.playbackCommandGeneration == completionGeneration &&
            session.isPreparationCurrent(preparationGeneration)) {
          session.finishCompletionAdvance(
            commandGeneration: completionGeneration,
            preparationGeneration: preparationGeneration,
          );
          _syncNotificationState();
          _notifyPlaybackChanged(session.id);
        }
      }
      if (_isRegisteredSession(session) &&
          session.playbackCommandGeneration == completionGeneration &&
          session.isPreparationCurrent(preparationGeneration)) {
        if (seekSucceeded) {
          await _startSessionPlayback(
            session,
            shouldStartTriggerCountdown: false,
          );
        } else {
          session.loadedPath = null;
          await prepareAndPlay(
            session,
            nextPath: nextTarget.path,
            targetQueueIndex: nextTarget.queueIndex,
            forceStartAtZero: true,
          );
        }
      }
    } else {
      await prepareAndPlay(
        session,
        nextPath: nextTarget.path,
        targetQueueIndex: nextTarget.queueIndex,
      );
    }
  }

  PlaybackAdvanceResult? _nextPathFor(
    PlaybackSession session, {
    required bool forward,
    bool manualAdvance = false,
  }) {
    if (_hasDetachedPlaybackQueueCurrent(session) &&
        session.playbackQueue!.expandedTracks.isEmpty) {
      return null;
    }
    return _playbackQueueResolver.resolveAdvance(
      scope: _playbackQueueScopeFor(
        session,
        currentPath: session.currentTrackPath,
      ),
      forward: forward,
      loopMode: session.loopMode,
      nextInt: _random.nextInt,
      manualAdvance: manualAdvance,
    );
  }

  bool _hasAdjacentPathFor(PlaybackSession session, {required bool forward}) {
    if (session.queueLoadingRequired) {
      // The exact loop scope is resolved when the user requests navigation.
      return session.playbackQueue == null ||
          session.playbackQueue!.trackCount > 1;
    }
    return _playbackQueueResolver.hasAdjacentInScope(
      scope: _playbackQueueScopeFor(
        session,
        currentPath: session.currentTrackPath,
        repositionCurrentIndex: false,
      ),
      loopMode: session.loopMode,
    );
  }
}

part of 'playback_facade.dart';

final class PlaybackNativeSnapshotApplication {
  const PlaybackNativeSnapshotApplication({
    required this.snapshot,
    required this.session,
    required this.previousTrackPath,
    required this.trackChanged,
    required this.playbackIntentChanged,
  });

  const PlaybackNativeSnapshotApplication.notApplied(this.snapshot)
    : session = null,
      previousTrackPath = null,
      trackChanged = false,
      playbackIntentChanged = false;

  final NativePlaybackSnapshot snapshot;
  final PlaybackSession? session;
  final String? previousTrackPath;
  final bool trackChanged;
  final bool playbackIntentChanged;

  bool get applied => session != null;
}

extension PlaybackNativeStateCoordinator on PlaybackFacade {
  bool _isResumeTarget(MapEntry<String, String> target) {
    final session = _service.sessions[target.key];
    return session != null &&
        session.currentTrackPath.isNotEmpty &&
        PathMatcher.equalsNormalized(session.currentTrackPath, target.value) &&
        session.state.processingState != ProcessingState.completed;
  }

  Map<String, String> _captureActivePlayback() => {
    for (final session in _service.sessions.values)
      if (_isPlaybackActive(session) &&
          session.currentTrackPath.isNotEmpty &&
          session.state.processingState != ProcessingState.completed)
        session.id: session.currentTrackPath,
  };

  Future<bool> _resumePlaybackBatch(PlaybackCommandPort commands) async {
    final sequence = _recordedPauseSequence;
    final results = await Future.wait(
      _resumeBatch.entries.where(_isResumeTarget).toList().map((target) async {
        final session = _service.sessions[target.key]!;
        if (_isPlaybackActive(session)) return null;
        session.lastPlayedAt = DateTime.now();
        try {
          if (await _startPausedSession(session, commands)) return null;
        } catch (error, stackTrace) {
          AppLogService.error(
            'resume_playback_failed sessionId=${session.id}',
            error: error,
            stackTrace: stackTrace,
          );
        }
        return isRegisteredSession(session) ? target : null;
      }),
    );
    final failed = results.whereType<MapEntry<String, String>>().where(
      (target) =>
          _isResumeTarget(target) &&
          !_isPlaybackActive(_service.sessions[target.key]!),
    );
    final retryTargets = Map<String, String>.fromEntries(failed);
    if (!_disposed && sequence == _recordedPauseSequence) {
      _resumeRetryTargets = retryTargets;
      _scheduleResumeBatch(Map.of(retryTargets));
    }
    return retryTargets.isEmpty;
  }

  Future<void> _reconcileAudioDeviceDisconnection(bool routeChanged) async {
    final sequence = ++_pauseSequence;
    final generations = {
      for (final session in _service.sessions.values)
        if (_isPlaybackActive(session))
          session.id: (
            session,
            session.loadGeneration,
            session.playbackCommandGeneration,
          ),
    };
    final paused = await nativeRepository.handleDeviceDisconnected(
      routeChanged: routeChanged,
    );
    if (!paused || generations.isEmpty) return;
    final result = await nativeRepository.snapshot();
    final snapshots = result.valueOrNull?.sessions;
    if (snapshots == null) return;
    final snapshotsById = {
      for (final snapshot in snapshots) snapshot.sessionId: snapshot,
    };
    final confirmed = <String, String>{};
    var settledAny = false;
    for (final entry in generations.entries) {
      final (session, loadGeneration, commandGeneration) = entry.value;
      if (!isRegisteredSession(session) ||
          session.loadGeneration != loadGeneration ||
          session.playbackCommandGeneration != commandGeneration) {
        continue;
      }
      final snapshot = snapshotsById[entry.key];
      if (snapshot != null && (snapshot.playWhenReady || snapshot.playing)) {
        continue;
      }
      // Invalidate any in-flight prepare/start from this generation so it
      // cannot restart playback after the audio device disconnected.
      session.invalidatePreparation();
      session.failTransportCommand(session.transportCommandId);
      if (snapshot != null &&
          (snapshot.transportCommandId ?? session.transportCommandId) >=
              session.transportCommandId) {
        _applyPauseSnapshot(snapshot);
      } else {
        session.loadedPath = null;
        if (session.state.processingState != ProcessingState.completed) {
          session.setOptimisticState(
            playing: false,
            processingState: ProcessingState.idle,
          );
        }
      }
      session.confirmPaused();
      _service.publishSession(session);
      confirmed[session.id] = session.currentTrackPath;
      settledAny = true;
    }
    _rememberPausedBatch(confirmed, sequence: sequence);
    if (settledAny) {
      _notifySessionStateChanged();
      _onRuntimeStateChanged?.call();
      scheduleSessionStatePersistence();
    }
  }

  void _applyPauseSnapshot(NativePlaybackSnapshot snapshot) {
    final commands = _commandPort;
    if (commands != null) {
      commands.handleNativeSnapshot(snapshot);
    } else {
      applyNativeSnapshot(
        snapshot,
        hasLibraryTrack: (path) => _persistedTrackResolver?.call(path) != null,
      );
    }
  }

  void _bindSessionListeners(PlaybackSession session) {
    final stateSub = session.stateTransitionStream.listen((transition) {
      if (!_service.sessions.containsKey(session.id)) return;

      final eventState = transition.state;
      final previousState = transition.previousState;
      final previousPlaying = previousState.playing;
      final previousProcessing = previousState.processingState;
      final isNewCompletion =
          previousProcessing != ProcessingState.completed &&
          eventState.processingState == ProcessingState.completed;
      if (isNewCompletion) _pruneResumeBatch();
      final currentGeneration = session.playbackCommandGeneration;
      final shouldAutoAdvanceAfterCompletion =
          isNewCompletion &&
          !nativeRepository.handlesQueueCompletion &&
          session.state.processingState == ProcessingState.completed &&
          !session.loopMode.isOneShot &&
          !session.completedByTrackStop &&
          !session.isLoading &&
          !session.isAdvancingAfterCompletion &&
          session.playbackError == null &&
          _commandPort?.resolveAdvance(session, forward: true) != null &&
          session.lastHandledCompletionGeneration != currentGeneration;
      if (shouldAutoAdvanceAfterCompletion) {
        session.beginCompletionAdvance(
          commandGeneration: currentGeneration,
          markHandled: true,
        );
      }
      session.reconcilePlaybackState();
      _service.publishSession(session);
      _onRuntimeStateChanged?.call();
      _onSessionStateChanged?.call();

      if (previousPlaying != eventState.playing ||
          previousProcessing != eventState.processingState) {
        scheduleSessionStatePersistence(sessionId: session.id);
      }

      if (isNewCompletion && shouldAutoAdvanceAfterCompletion) {
        _dispatchSessionCompleted(session.id);
      }
    });
    session.subscriptions.add(stateSub);

    final positionSub = session.positionStream.listen((position) {
      if (!_service.sessions.containsKey(session.id)) return;
      final bucket = position.inSeconds ~/ positionBucketSeconds;
      if (bucket != session.lastPersistedPositionBucket) {
        session.lastPersistedPositionBucket = bucket;
        _scheduleSessionPlaybackStatePersistence(session.id);
      }
      _onSessionPositionChanged?.call(session, position);
    });
    session.subscriptions.add(positionSub);

    final durationSub = session.durationStream.listen((_) {
      if (!_service.sessions.containsKey(session.id)) return;
      _scheduleSessionPlaybackStatePersistence(
        session.id,
        delay: const Duration(milliseconds: 1500),
      );
      _onSessionDurationChanged?.call(session.id);
    });
    session.subscriptions.add(durationSub);
  }

  void _dispatchSessionCompleted(String sessionId) {
    final callback = _onSessionCompleted;
    final session = _service.sessions[sessionId];
    if (callback == null || session == null) return;
    final commandGeneration = session.playbackCommandGeneration;
    final preparationGeneration = session.loadGeneration;
    unawaited(() async {
      try {
        await callback(sessionId);
      } catch (error, stackTrace) {
        if (isRegisteredSession(session) &&
            session.finishCompletionAdvance(
              commandGeneration: commandGeneration,
              preparationGeneration: preparationGeneration,
              error: error.toString(),
            )) {
          _notifySessionStateChanged(session);
          _onRuntimeStateChanged?.call();
        }
        AppLogService.error(
          'PlaybackFacade.sessionCompleted error',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }());
  }

  void updateNativeSessionRetainedContentUris(
    String sessionId,
    Iterable<String> retainedUris,
  ) {
    final next = retainedUris.where(PathMatcher.isContentUri).toSet();
    final previous = _nativeRetainedContentUrisBySession[sessionId];
    if (previous == null
        ? next.isEmpty
        : previous.length == next.length && previous.containsAll(next)) {
      return;
    }
    if (next.isEmpty) {
      _nativeRetainedContentUrisBySession.remove(sessionId);
    } else {
      _nativeRetainedContentUrisBySession[sessionId] = Set.unmodifiable(next);
    }
    _nativePersistedUriReferenceRevision += 1;
    _emitPersistedUriReferenceRevision();
  }

  void replaceNativeRetainedContentUris(
    Iterable<NativePlaybackSnapshot> snapshots,
  ) {
    final next = <String, Set<String>>{
      for (final snapshot in snapshots)
        if (snapshot.retainedUris.where(PathMatcher.isContentUri).isNotEmpty)
          snapshot.sessionId: snapshot.retainedUris
              .where(PathMatcher.isContentUri)
              .toSet(),
    };
    var changed =
        !_nativeRetainedContentUriInventoryReady ||
        next.length != _nativeRetainedContentUrisBySession.length;
    if (!changed) {
      for (final entry in next.entries) {
        final previous = _nativeRetainedContentUrisBySession[entry.key];
        if (previous == null ||
            previous.length != entry.value.length ||
            !previous.containsAll(entry.value)) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) return;
    _nativeRetainedContentUriInventoryReady = true;
    _nativeRetainedContentUrisBySession
      ..clear()
      ..addAll(
        next.map((key, value) => MapEntry(key, Set.unmodifiable(value))),
      );
    _nativePersistedUriReferenceRevision += 1;
    _emitPersistedUriReferenceRevision();
  }

  Future<bool> refreshNativeRetainedContentUriInventory() async {
    final response = await nativeRepository.snapshot();
    final bundle = response.valueOrNull;
    if (bundle == null) return false;
    replaceNativeRetainedContentUris(bundle.sessions);
    return true;
  }

  void _removeNativeRetainedContentUris(Iterable<String> sessionIds) {
    var changed = false;
    for (final sessionId in sessionIds) {
      changed =
          _nativeRetainedContentUrisBySession.remove(sessionId) != null ||
          changed;
    }
    if (!changed) return;
    _nativePersistedUriReferenceRevision += 1;
    _emitPersistedUriReferenceRevision();
  }

  void forgetNativeSessionRetainedContentUris(String sessionId) {
    _removeNativeRetainedContentUris(<String>[sessionId]);
  }

  void _clearNativeRetainedContentUris() {
    final changed =
        !_nativeRetainedContentUriInventoryReady ||
        _nativeRetainedContentUrisBySession.isNotEmpty;
    _nativeRetainedContentUriInventoryReady = true;
    _nativeRetainedContentUrisBySession.clear();
    if (!changed) return;
    _nativePersistedUriReferenceRevision += 1;
    _emitPersistedUriReferenceRevision();
  }

  Future<void> get pendingSessionPreparation =>
      _service.pendingSessionPreparation;
  bool get hasScheduledSessionStatePersistence =>
      _service.saveSessionStateTimer != null;
  bool get hasScheduledSessionOrderPersistence =>
      _service.saveSessionOrderTimer != null;
  PlaybackSession? sessionById(String sessionId) =>
      _service.sessionById(sessionId);
  List<PlaybackSession> get ordinarySessions => _service.activeSessions
      .where((session) => !session.isPlaybackQueue)
      .toList(growable: false);

  int nextTransportCommandId() => ++_transportCommandSequence;

  bool isRegisteredSession(PlaybackSession session) =>
      !session.isDisposed && identical(_service.sessions[session.id], session);

  void markSessionStateDirty([String? sessionId]) {
    _service.markSessionStateDirty();
    publishSessionState(sessionId);
  }

  void syncPresentationState({
    required String? focusedSessionId,
    required int coverGeneration,
    bool? isInitialized,
    bool refreshSessions = true,
  }) {
    final current = _service.aggregate.state;
    _service.syncSlice(
      activeSessions: _service.activeSessions,
      playingSessionCount: _service.playingSessionCount,
      focusedSessionId: focusedSessionId,
      coverGeneration: coverGeneration,
      isInitialized: isInitialized ?? current.isInitialized,
      refreshSessions: refreshSessions,
    );
  }

  Future<void> removeSessionsForTrackPaths(Iterable<String> trackPaths) async {
    final removedPaths = trackPaths.toSet();
    final sessionIds = _service.sessions.values
        .where((session) => removedPaths.contains(session.currentTrackPath))
        .map((session) => session.id)
        .toList(growable: false);
    if (sessionIds.isEmpty) return;
    await removeSessions(sessionIds, persist: false, notify: false);
  }

  void applyFadeMultiplierToPlayingSessions(double multiplier) {
    for (final session in _service.sessions.values) {
      if (multiplier != 1 && !session.playbackRequested) continue;
      unawaited(nativeRepository.setFadeMultiplier(session.id, multiplier));
    }
  }

  void observeTransportCommandId(int? commandId) {
    if (commandId != null && commandId > _transportCommandSequence) {
      _transportCommandSequence = commandId;
    }
  }

  void applyNativeProgress(NativePlaybackProgressUpdate progress) {
    if (_service.sessions[progress.sessionId]?.pendingNativeTrackPath != null) {
      return;
    }
    _service.applyNativeProgress(progress);
  }

  PlaybackNativeSnapshotApplication applyNativeSnapshot(
    NativePlaybackSnapshot snapshot, {
    required bool Function(String path) hasLibraryTrack,
  }) {
    if (snapshot.resumePauseBatch.isNotEmpty) {
      // The native service publishes the session states before the batch event.
      // Use the event only to identify which pauses belong together.
      final candidates = <String, String>{};
      for (final paused in snapshot.resumePauseBatch) {
        final session = _service.sessions[paused.sessionId];
        if (session == null ||
            paused.playWhenReady ||
            session.transportCommandId != (paused.transportCommandId ?? 0)) {
          continue;
        }
        final path = _normalizeNativeSnapshot(
          paused,
          hasLibraryTrack: hasLibraryTrack,
        ).path;
        if (path != null) candidates[paused.sessionId] = path;
      }
      _rememberPausedBatch(candidates);
      return PlaybackNativeSnapshotApplication.notApplied(snapshot);
    }
    observeTransportCommandId(snapshot.transportCommandId);
    final normalized = _normalizeNativeSnapshot(
      snapshot,
      hasLibraryTrack: hasLibraryTrack,
    );
    final session = _service.sessions[normalized.sessionId];
    if (session == null || session.pendingNativeTrackPath != null) {
      return PlaybackNativeSnapshotApplication.notApplied(normalized);
    }
    final previousTrackPath = session.currentTrackPath;
    final previousState = session.state;
    final previousIsPlaybackStarting = session.isPlaybackStarting;
    final previousPendingPlayingIntent = session.pendingPlayingIntent;
    if (!_service.applyNativeSnapshot(normalized)) {
      return PlaybackNativeSnapshotApplication.notApplied(normalized);
    }
    if (normalized.playing) _resumeRetryTargets.remove(session.id);
    if (previousTrackPath != session.currentTrackPath ||
        session.state.processingState == ProcessingState.completed) {
      _pruneResumeBatch();
    }
    return PlaybackNativeSnapshotApplication(
      snapshot: normalized,
      session: session,
      previousTrackPath: previousTrackPath,
      trackChanged: session.currentTrackPath != previousTrackPath,
      playbackIntentChanged:
          session.state == previousState &&
          (session.isPlaybackStarting != previousIsPlaybackStarting ||
              session.pendingPlayingIntent != previousPendingPlayingIntent),
    );
  }

  NativePlaybackSnapshot _normalizeNativeSnapshot(
    NativePlaybackSnapshot snapshot, {
    required bool Function(String path) hasLibraryTrack,
  }) {
    final rawPath = snapshot.resolvedPath;
    if (rawPath == null || rawPath.isEmpty) return snapshot;
    final resolvedPath = resolveRetargetedPath(rawPath);
    final currentSession = _service.sessions[snapshot.sessionId];
    final currentSessionPath = currentSession?.currentTrackPath;
    if (currentSession != null &&
        currentSessionPath != null &&
        currentSessionPath.isNotEmpty &&
        PathMatcher.equalsNormalized(resolvedPath, rawPath)) {
      final originalTrack = _sessionTrackForResolvedPath(
        currentSession,
        resolvedPath,
      );
      if (originalTrack != null &&
          PathMatcher.equalsNormalized(
            resolveRetargetedPath(originalTrack.path),
            resolvedPath,
          )) {
        return snapshot.copyWith(
          path: originalTrack.path,
          uri: _snapshotUriForPath(originalTrack.path),
        );
      }
    }
    if (!PathMatcher.equalsNormalized(resolvedPath, rawPath)) {
      return snapshot.copyWith(
        path: resolvedPath,
        uri: _snapshotUriForPath(resolvedPath),
      );
    }
    if (currentSessionPath == null || currentSessionPath.isEmpty) {
      return snapshot;
    }
    final resolvedSessionPath = resolveRetargetedPath(currentSessionPath);
    if (PathMatcher.equalsNormalized(resolvedSessionPath, resolvedPath) ||
        hasLibraryTrack(resolvedPath) ||
        !hasLibraryTrack(resolvedSessionPath)) {
      return snapshot;
    }
    return snapshot.copyWith(
      path: resolvedSessionPath,
      uri: _snapshotUriForPath(resolvedSessionPath),
    );
  }

  MusicTrack? _sessionTrackForResolvedPath(
    PlaybackSession session,
    String resolvedPath,
  ) {
    final track = session.trackForPath(resolvedPath);
    if (track != null) return track;
    final originalPath = originalPathForRetargeted(resolvedPath);
    if (originalPath != null) {
      return session.trackForPath(originalPath);
    }
    return null;
  }

  String _snapshotUriForPath(String value) {
    if (PathMatcher.isContentUri(value) || PathMatcher.isRemoteUri(value)) {
      return value;
    }
    return Uri.file(value).toString();
  }

  void publishSessionActivated(String sessionId) {
    if (sessionId.isEmpty || _disposed || _sessionActivations.isClosed) return;
    _sessionActivations.add(sessionId);
  }

  Future<({bool succeeded, Iterable<String> confirmedSessionIds})>
  _pauseAllSessions() async {
    final candidates = _captureActivePlayback();
    final sequence = ++_pauseSequence;
    final confirmed = <String, String>{};
    final requestedSessions = <PlaybackSession, (int, int)>{};
    for (final session in _service.sessions.values) {
      session.invalidatePreparation();
      session.failTransportCommand(session.transportCommandId);
      requestedSessions[session] = (
        session.loadGeneration,
        session.playbackCommandGeneration,
      );
      _service.publishSession(session);
    }
    final response = await nativeRepository.pauseAll();
    if (response.isFailure) {
      _logNativeCommandFailure('pauseAllSessions', response);
    }
    final snapshotResult = await nativeRepository.snapshot();
    if (snapshotResult.isFailure) {
      _logNativeCommandFailure('pauseAllSessions.snapshot', snapshotResult);
    }
    final nativeSessions = {
      for (final snapshot
          in snapshotResult.valueOrNull?.sessions ??
              const <NativePlaybackSnapshot>[])
        snapshot.sessionId: snapshot,
    };
    for (final entry in requestedSessions.entries) {
      final session = entry.key;
      if (!isRegisteredSession(session) ||
          session.loadGeneration != entry.value.$1 ||
          session.playbackCommandGeneration != entry.value.$2) {
        continue;
      }
      final snapshot = nativeSessions[session.id];
      if (snapshot == null && response.isFailure) continue;
      if (snapshot != null) {
        final commandId = snapshot.transportCommandId;
        if (commandId != null && commandId < session.transportCommandId) {
          continue;
        }
        _applyPauseSnapshot(snapshot);
      } else {
        session.loadedPath = null;
        if (session.state.processingState != ProcessingState.completed) {
          session.setOptimisticState(processingState: ProcessingState.idle);
        }
      }
      if (snapshot != null && (snapshot.playWhenReady || snapshot.playing)) {
        continue;
      }
      session.confirmPaused();
      if (candidates.containsKey(session.id)) {
        confirmed[session.id] = session.currentTrackPath;
      }
    }
    // A successful pause can retire the native runtime before the snapshot.
    // After a failure, only sessions confirmed by a snapshot enter the batch.
    _rememberPausedBatch(confirmed, sequence: sequence);
    _notifySessionStateChanged();
    _onRuntimeStateChanged?.call();
    scheduleSessionStatePersistence();
    return (succeeded: response.isOk, confirmedSessionIds: confirmed.keys);
  }
}

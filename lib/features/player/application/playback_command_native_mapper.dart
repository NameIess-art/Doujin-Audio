part of 'playback_command_coordinator.dart';

extension PlaybackCommandNativeMapper on PlaybackCommandCoordinator {
  void _handleNativePlaybackSnapshot(NativePlaybackSnapshot snapshot) {
    if (snapshot.audioDeviceDisconnectedSessionIds.isNotEmpty) {
      var settledAny = false;
      var audibleChanged = false;
      var pausedPlaying = false;
      for (final sessionId in snapshot.audioDeviceDisconnectedSessionIds) {
        final session = _sessions[sessionId];
        if (session == null ||
            !(session.state.playing ||
                session.playbackRequested ||
                session.isLoading ||
                session.pendingNativeTrackPath != null)) {
          continue;
        }
        final wasPlaying = session.state.playing;
        session.invalidatePreparation();
        session.failTransportCommand(session.transportCommandId);
        session.confirmPaused();
        if (_audibleTrackPaths.remove(sessionId) != null) {
          audibleChanged = true;
        }
        if (wasPlaying) pausedPlaying = true;
        _syncActivePlaybackCacheLease(session);
        _playbackFacade.publishSessionState(sessionId);
        _playbackFacade.scheduleSessionStatePersistence(sessionId: sessionId);
        settledAny = true;
      }
      if (audibleChanged) _onAudiblePlaybackChanged?.call();
      if (settledAny) {
        _timerFacade.reconcileTrackStopTargets();
        if (pausedPlaying) _timerFacade.onNativePlaybackPaused();
        _syncNotificationState(immediateUnifiedSync: true);
        _notifyPlaybackChangedCallback();
      }
      return;
    }
    if (snapshot.hasRetainedUrisPayload) {
      _playbackFacade.updateNativeSessionRetainedContentUris(
        snapshot.sessionId,
        snapshot.retainedUris,
      );
    }
    final currentSession = _sessions[snapshot.sessionId];
    final wasPlaying = currentSession?.state.playing == true;
    final wasDetachedCurrent =
        currentSession != null &&
        _hasDetachedPlaybackQueueCurrent(currentSession);
    final discardDetachedQueuePrefix =
        currentSession?.hasDetachedQueueTrack == true &&
        snapshot.discardedQueuePrefix;
    var consumeDetachedTrack = false;
    if (snapshot.queueIndex >= 0 &&
        currentSession != null &&
        (currentSession.customQueueTracks?.isNotEmpty == true ||
            currentSession.isPlaybackQueue)) {
      // Translating the native index only needs the cached paths and indices.
      final scope =
          (discardDetachedQueuePrefix
              ? currentSession.nativePlaybackQueueScopeCache
              : null) ??
          _playbackQueueScopeFor(
            currentSession,
            currentPath: discardDetachedQueuePrefix
                ? currentSession.customQueueTracks?.firstOrNull?.path ??
                      currentSession.currentTrackPath
                : snapshot.path ?? currentSession.currentTrackPath,
            repositionCurrentIndex: false,
          );
      final nativeIndex = discardDetachedQueuePrefix
          ? snapshot.queueIndex + 1
          : snapshot.queueIndex;
      if (nativeIndex < scope.queueIndices.length &&
          (snapshot.path == null ||
              PathMatcher.equalsNormalized(
                scope.paths[nativeIndex],
                _playbackFacade.resolveRetargetedPath(snapshot.path!),
              ))) {
        final queueIndex = scope.queueIndices[nativeIndex];
        consumeDetachedTrack = discardDetachedQueuePrefix && queueIndex > 0;
        snapshot = snapshot.copyWith(
          queueIndex: consumeDetachedTrack ? queueIndex - 1 : queueIndex,
        );
      }
    }
    final application = _playbackFacade.applyNativeSnapshot(
      snapshot,
      hasLibraryTrack: (path) =>
          currentSession != null &&
          sessionTrackForPath(currentSession, path) != null,
    );
    if (!application.applied) return;
    final normalizedSnapshot = application.snapshot;
    if (_subtitleTarget?.sessionId == snapshot.sessionId) _syncPlaybackSubtitle();
    final audible =
        normalizedSnapshot.playing &&
        normalizedSnapshot.processingState == 'ready';
    if (_onAudiblePlaybackChanged case final onChanged?) {
      final audiblePath = audible
          ? application.session!.currentTrackPath
          : null;
      if (audiblePath != _audibleTrackPaths[snapshot.sessionId]) {
        if (audiblePath == null) {
          _audibleTrackPaths.remove(snapshot.sessionId);
        } else {
          _audibleTrackPaths[snapshot.sessionId] = audiblePath;
        }
        onChanged();
      }
    }
    _timerFacade.reconcileTrackStopTargets();
    if (!wasPlaying &&
        (application.snapshot.playing || application.snapshot.playWhenReady)) {
      _timerFacade.onNativePlaybackStarted();
    }
    if (wasPlaying && !application.snapshot.playWhenReady) {
      _timerFacade.onNativePlaybackPaused();
    }
    _syncActivePlaybackCacheLease(application.session!);
    final session = application.session;
    final previousTrackPath = application.previousTrackPath;
    if (consumeDetachedTrack && session != null) {
      session.customQueueTracks = session.playbackQueue?.expandedTracks;
      session.hasDetachedQueueTrack = false;
    }

    // Update track duration in library if it was unknown
    if (session != null &&
        previousTrackPath != null &&
        (application.trackChanged || consumeDetachedTrack)) {
      _refreshNotificationSubtitleForSession(
        session,
        position: session.position,
        syncNotification: false,
      );
      if (defaultTargetPlatform == TargetPlatform.android) {
        _lastSyncedNativeArtwork.remove(session.id);
        final nextTrack = sessionTrackForPath(session, session.currentTrackPath);
        if (resolvedPlaybackCoverPathForTrack(
              nextTrack,
              trackPath: session.currentTrackPath,
            ) ==
            null) {
          unawaited(
            _resolveNotificationCoverPathForTrack(
              nextTrack,
              trackPath: session.currentTrackPath,
            ).then((_) => syncNativePlaybackArtwork()),
          );
        } else {
          syncNativePlaybackArtwork();
        }
      }
      _playbackFacade.markSessionStateDirty(session.id);
      _syncNotificationState();
      _playbackFacade.scheduleSessionStatePersistence(
        sessionId: session.id,
        delay: const Duration(milliseconds: 800),
      );
      _notifyPlaybackChanged(snapshot.sessionId);
    }
    if (wasDetachedCurrent &&
        !consumeDetachedTrack &&
        !snapshot.discardedQueuePrefix &&
        session != null &&
        session.currentQueueIndex > 0) {
      unawaited(syncPlaybackQueueSession(session));
    }
    final trackPath = session?.currentTrackPath;
    if (trackPath != null && normalizedSnapshot.duration != null) {
      final track = sessionTrackForPath(session!, trackPath);
      if (track != null && track.duration == Duration.zero) {
        final updatedTrack = track.copyWith(
          duration: normalizedSnapshot.duration!,
        );
        _libraryFacade.updateTrackDuration(trackPath, updatedTrack.duration);
        _playbackFacade.replaceSessionTrackSnapshots(updatedTrack);
      }
    }
    if (application.playbackIntentChanged) {
      _notifyPlaybackChanged(snapshot.sessionId);
    }
  }
}

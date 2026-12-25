part of 'playback_command_coordinator.dart';

extension PlaybackCommandRestore on PlaybackCommandCoordinator {
  Future<void> restorePersistedRuntime(
    List<PlaybackSession> restoredSessions, {
    required String? focusedSessionId,
  }) async {
    try {
      final initialNativeRuntime = await _applyNativeRuntimeSnapshot(
        syncUi: false,
      );
      if (initialNativeRuntime == null) return;
      if (initialNativeRuntime.focusedSessionId == null &&
          focusedSessionId != null &&
          _sessions.containsKey(focusedSessionId)) {
        _notificationFacade.setFocusedSession(focusedSessionId);
      }
      // Missing native sessions stay as persisted definitions. Their sources,
      // queues and players are prepared only when playback is requested.
      _syncNotificationState(immediateUnifiedSync: true);
      if (_sessions.isNotEmpty) _notifyPlaybackChanged();
    } catch (error, stackTrace) {
      _logRestoreFailure(error, stackTrace);
    }
  }

  Future<void> reconcileNativeRuntime({bool Function()? canApply}) =>
      _applyNativeRuntimeSnapshot(syncUi: true, canApply: canApply);

  Future<NativePlaybackBundleSnapshot?> _applyNativeRuntimeSnapshot({
    required bool syncUi,
    bool Function()? canApply,
  }) async {
    final response = await _nativePlaybackRepository.snapshot();
    if (canApply?.call() == false) return null;
    final bundle = response.valueOrNull;
    if (bundle == null) {
      AppLogService.warning(
        'native_playback_snapshot_failed '
        'code=${response.errorCodeOrNull} error=${response.errorOrNull}',
      );
      return null;
    }
    _playbackFacade.replaceNativeRetainedContentUris(bundle.sessions);
    final previousFocus = _notificationFacade.focusedSessionId;
    var appliedLiveSnapshot = false;
    for (final snapshot in bundle.sessions) {
      if (!_sessions.containsKey(snapshot.sessionId)) {
        AppLogService.warning(
          'native_playback_unmatched_session_preserved '
          'sessionId=${snapshot.sessionId}',
        );
        continue;
      }
      // Idle native definitions may predate local paused edits. Only a live
      // playback runtime can replace the persisted definition during reconnect.
      if (!snapshot.playWhenReady && snapshot.processingState == 'idle') {
        continue;
      }
      // The bundle already synchronized the retained URI inventory. Applying
      // this reply after a deferred queue load must not replay its URI list.
      final playbackSnapshot = snapshot.hasRetainedUrisPayload
          ? snapshot.copyWith(hasRetainedUrisPayload: false)
          : snapshot;
      final session = _sessions[snapshot.sessionId]!;
      final nativePath = snapshot.resolvedPath;
      // A changed native item can refer to a catalog path outside the session
      // preview. Wait for membership information before normalizing that path.
      if (nativePath != null &&
          !PathMatcher.equalsNormalized(nativePath, session.currentTrackPath) &&
          session.trackForPath(nativePath) == null) {
        final ready = _playbackFacade.waitForStartupLibraryTracks();
        if (ready != null) {
          await ready;
          if (canApply?.call() == false ||
              !identical(_sessions[session.id], session)) {
            continue;
          }
        }
      }
      if (session.queueLoadingRequired ||
          _nativeSnapshotsWaitingForQueue.containsKey(session)) {
        await _applyNativeSnapshotAfterQueueLoad(
          session,
          playbackSnapshot,
          canApply: canApply,
        );
        if (canApply?.call() == false) return null;
      } else {
        _handleNativePlaybackSnapshot(playbackSnapshot);
      }
      appliedLiveSnapshot = true;
    }
    final focusedSessionId = bundle.focusedSessionId;
    if (focusedSessionId != null && _sessions.containsKey(focusedSessionId)) {
      _notificationFacade.setFocusedSession(focusedSessionId);
    }
    if (appliedLiveSnapshot && defaultTargetPlatform == TargetPlatform.android) {
      for (final session in _sessions.values) {
        final loadedPath = session.loadedPath;
        if (loadedPath == null || loadedPath.isEmpty) continue;
        final track = sessionTrackForPath(session, session.currentTrackPath);
        if (resolvedPlaybackCoverPathForTrack(
              track,
              trackPath: session.currentTrackPath,
            ) ==
            null) {
          unawaited(
            _resolveNotificationCoverPathForTrack(
              track,
              trackPath: session.currentTrackPath,
            ).then((_) => syncNativePlaybackArtwork()),
          );
        }
      }
      syncNativePlaybackArtwork();
    }
    if (syncUi &&
        (appliedLiveSnapshot ||
            _notificationFacade.focusedSessionId != previousFocus)) {
      _syncNotificationState(immediateUnifiedSync: true);
      // Applying each live snapshot already publishes its session. Refresh
      // shared presentation state for focus changes without rebuilding the list.
      if (_sessions.isNotEmpty) _notifyPlaybackChangedCallback();
    }
    return bundle;
  }

  Future<void> _applyNativeSnapshotAfterQueueLoad(
    PlaybackSession session,
    NativePlaybackSnapshot snapshot, {
    bool Function()? canApply,
  }) async {
    final pending = _nativeSnapshotsWaitingForQueue.containsKey(session);
    _nativeSnapshotsWaitingForQueue[session] = snapshot;
    try {
      final loaded = await _playbackFacade.ensureSessionQueueLoaded(session.id);
      if (loaded && !pending && canApply?.call() != false) {
        final latest = _nativeSnapshotsWaitingForQueue.remove(session);
        if (latest != null) _handleNativePlaybackSnapshot(latest);
      }
    } catch (error, stackTrace) {
      if (!pending) _logRestoreFailure(error, stackTrace);
    } finally {
      if (!pending) _nativeSnapshotsWaitingForQueue.remove(session);
    }
  }

  void _logRestoreFailure(Object error, StackTrace stackTrace) {
    AppLogService.error(
      'playback_runtime_restore_failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

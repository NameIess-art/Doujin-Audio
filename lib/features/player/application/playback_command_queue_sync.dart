part of 'playback_command_coordinator.dart';

extension PlaybackCommandQueueSync on PlaybackCommandCoordinator {
  Future<bool> synchronizeLoopMode(
    PlaybackSession session,
    SessionLoopMode mode,
  ) async {
    if (!_isRegisteredSession(session) || session.loadedPath == null) {
      return false;
    }
    final generation = session.loadGeneration;
    final queueRevision = session.queueVersion;
    final previousQueue = session.nativePlaybackQueueCache;
    final builtQueue = await _nativePlaybackQueueWithBaseKey(
      session,
      currentPath: session.currentTrackPath,
    );
    final nativeQueue = builtQueue.queue;
    final builtBaseKey = builtQueue.baseKey;
    if (!_isRegisteredSession(session) ||
        session.loadGeneration != generation ||
        session.queueVersion != queueRevision ||
        session.loopMode != mode) {
      return false;
    }
    final scopeChanged =
        previousQueue == null ||
        previousQueue.length != nativeQueue.length ||
        previousQueue.indexed.any(
          (item) => item.$2['path'] != nativeQueue[item.$1]['path'],
        );
    final result = scopeChanged
        ? await _nativePlaybackRepository.updateQueue(
            session.id,
            queue: nativeQueue,
            queueRevision: queueRevision,
            queueStartIndex: _nativePlaybackQueueStartIndexFor(
              session,
              currentPath: session.currentTrackPath,
            ),
            repeatOne: mode == SessionLoopMode.single,
            repeatAll: mode != SessionLoopMode.single && !mode.isOneShot,
            shuffle: mode.isShuffle,
          )
        : await _nativePlaybackRepository.setRepeatOne(
            session.id,
            mode == SessionLoopMode.single,
            repeatAll: mode != SessionLoopMode.single && !mode.isOneShot,
            shuffle: mode.isShuffle,
          );
    if (!_isRegisteredSession(session) ||
        session.loadGeneration != generation ||
        session.queueVersion != queueRevision ||
        session.loopMode != mode) {
      return false;
    }
    if (!result.isOk) {
      // A failed update must not make the locally built queue look native.
      session.clearNativePlaybackQueueCache();
      return false;
    }
    if (scopeChanged) {
      session.syncedNativeQueueBaseKey = builtBaseKey;
    }
    _playbackFacade.updateNativeSessionRetainedContentUris(
      session.id,
      <Object?>[
        session.currentTrackPath,
        for (final item in nativeQueue) ...<Object?>[
          item['path'],
          item['uri'],
          item['artUri'],
        ],
      ].whereType<String>(),
    );
    return true;
  }

  Future<bool> syncPlaybackQueueSession(
    PlaybackSession session, {
    bool selectFirst = false,
    bool preservePlaybackStarting = false,
  }) async {
    if (!_isRegisteredSession(session)) return false;
    final queueTracks =
        session.playbackQueue?.expandedTracks ?? const <MusicTrack>[];
    final previousPath = session.currentTrackPath;
    if (session.hasDetachedQueueTrack && session.currentQueueIndex > 0) {
      session.currentQueueIndex -= 1;
      session.hasDetachedQueueTrack = false;
    }
    final previousIndex = session.currentQueueIndex;
    final wasPlaying = session.playbackRequested;
    final wasPlaybackStarting = session.isPlaybackStarting;
    session.invalidatePreparation();
    if (preservePlaybackStarting &&
        wasPlaybackStarting &&
        (queueTracks.isNotEmpty || session.hasDetachedQueueTrack)) {
      session.beginPreparation(showLoading: false, autoPlay: true);
    }
    final generation = session.loadGeneration;
    final previousRuntimeTracks = session.customQueueTracks;
    final queueContainsCurrent =
        !session.hasDetachedQueueTrack &&
        previousIndex >= 0 &&
        previousIndex < queueTracks.length &&
        PathMatcher.equalsNormalized(
          queueTracks[previousIndex].path,
          previousPath,
        );
    MusicTrack? retainedCurrentTrack;
    if (session.hasDetachedQueueTrack && previousIndex == 0) {
      retainedCurrentTrack = previousRuntimeTracks?.firstOrNull;
    } else if (!selectFirst &&
        (session.loadedPath != null || session.hasDetachedQueueTrack) &&
        previousPath.isNotEmpty &&
        !queueContainsCurrent) {
      final index =
          previousRuntimeTracks?.indexWhere(
            (track) => PathMatcher.equalsNormalized(track.path, previousPath),
          ) ??
          -1;
      if (index >= 0) retainedCurrentTrack = previousRuntimeTracks![index];
    }
    final tracks = retainedCurrentTrack == null
        ? queueTracks
        : <MusicTrack>[retainedCurrentTrack, ...queueTracks];
    session.customQueueTracks = tracks;
    session.hasDetachedQueueTrack = retainedCurrentTrack != null;
    final queueRevision = session.queueVersion;

    if (tracks.isEmpty) {
      session.cancelPlaybackStart(generation);
      final hadNativeSession = session.loadedPath != null;
      session.currentTrackPath = '';
      session.currentQueueIndex = 0;
      session.loadedPath = null;
      session.resetStreamsForNewTrack();
      session.setOptimisticState(
        playing: false,
        processingState: ProcessingState.idle,
      );
      _notifyPlaybackChanged(session.id);
      if (!hadNativeSession) return false;
      final response = await _nativePlaybackRepository.removeSession(
        session.id,
      );
      if (!_isRegisteredSession(session) ||
          session.queueVersion != queueRevision ||
          session.loadGeneration != generation) {
        return false;
      }
      if (response.isOk) {
        _playbackFacade.forgetNativeSessionRetainedContentUris(session.id);
      }
      return false;
    } else {
      var nextIndex = retainedCurrentTrack != null
          ? 0
          : selectFirst
          ? 0
          : previousIndex.clamp(0, tracks.length - 1);
      if (!selectFirst && previousPath.isNotEmpty) {
        final matchingIndex =
            nextIndex >= 0 &&
                nextIndex < tracks.length &&
                PathMatcher.equalsNormalized(
                  tracks[nextIndex].path,
                  previousPath,
                )
            ? nextIndex
            : tracks.indexWhere(
                (track) =>
                    PathMatcher.equalsNormalized(track.path, previousPath),
              );
        if (matchingIndex >= 0) {
          nextIndex = matchingIndex;
        } else {
          nextIndex = previousIndex.clamp(0, tracks.length - 1);
        }
      }
      if (session.loadedPath == null && !wasPlaying) {
        final trackChanged =
            !PathMatcher.equalsNormalized(
              previousPath,
              tracks[nextIndex].path,
            ) ||
            (previousIndex < 0 && retainedCurrentTrack == null);
        session.currentQueueIndex = nextIndex;
        session.currentTrackPath = tracks[nextIndex].path;
        if (trackChanged || selectFirst) {
          session.resetStreamsForNewTrack();
          session.setOptimisticDuration(tracks[nextIndex].duration);
        }
        _notifyPlaybackChanged(session.id);
        _playbackFacade.scheduleSessionStatePersistence(sessionId: session.id);
        return true;
      }
      if (!selectFirst &&
          previousPath.isNotEmpty &&
          (retainedCurrentTrack != null ||
              (session.loadedPath != null &&
                  PathMatcher.equalsNormalized(
                    session.loadedPath!,
                    _playbackFacade.resolveRetargetedPath(previousPath),
                  ))) &&
          PathMatcher.equalsNormalized(tracks[nextIndex].path, previousPath)) {
        session.currentQueueIndex = nextIndex;
        session.currentTrackPath = tracks[nextIndex].path;
        _notifyPlaybackChanged(session.id);
        final builtQueue = await _nativePlaybackQueueWithBaseKey(
          session,
          currentPath: session.currentTrackPath,
        );
        final nativeQueue = builtQueue.queue;
        final builtBaseKey = builtQueue.baseKey;
        if (!_isRegisteredSession(session) ||
            session.queueVersion != queueRevision ||
            session.loadGeneration != generation) {
          return false;
        }
        final loopMode = session.loopMode;
        final result = await _nativePlaybackRepository.updateQueue(
          session.id,
          repeatOne: loopMode == SessionLoopMode.single,
          queue: nativeQueue,
          queueRevision: queueRevision,
          queueStartIndex: nativePlaybackQueueStartIndexFor(
            session,
            currentPath: session.currentTrackPath,
          ),
          repeatAll:
              (_nativePlaybackRepository.handlesQueueCompletion ||
                  retainedCurrentTrack == null) &&
              loopMode != SessionLoopMode.single &&
              !loopMode.isOneShot,
          shuffle: loopMode.isShuffle,
        );
        if (!_isRegisteredSession(session) ||
            session.queueVersion != queueRevision ||
            session.loadGeneration != generation) {
          return false;
        }
        if (result.isOk) {
          session.syncedNativeQueueBaseKey = builtBaseKey;
          if (result.valueOrNull != null) {
            _handleNativePlaybackSnapshot(result.valueOrNull!);
          }
        } else {
          session.clearNativePlaybackQueueCache();
          AppLogService.warning(
            'playback_queue_sync_failed',
            error: result.errorOrNull,
          );
        }
        _syncNotificationState();
        _playbackFacade.scheduleSessionStatePersistence(sessionId: session.id);
        _notifyPlaybackChanged(session.id);
        return result.isOk;
      } else {
        await prepareAndPlay(
          session,
          nextPath: tracks[nextIndex].path,
          autoPlay: wasPlaying,
          targetQueueIndex: nextIndex,
        );
        return false;
      }
    }
  }
}

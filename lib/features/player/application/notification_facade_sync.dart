part of 'notification_facade.dart';

typedef _TaskbarPlayedTrack = ({
  PlaybackSession session,
  String path,
  int key,
  int order,
  bool playing,
});

extension NotificationFacadeSync on NotificationFacade {
  PlaybackSession? _focusedSessionFrom(Iterable<PlaybackSession> sessions) =>
      _stateService.focusedSessionFrom(sessions);

  PlaybackSession? get _notificationFocusedSession =>
      _focusedSessionFrom(activeSessions);

  PlaybackSession? get notificationActionSession =>
      _stateService.notificationActionSession(
        activeSessions: activeSessions,
        queueSessions: activeSessions,
      );

  PlaybackSession? resolveNotificationSession([String? sessionId]) =>
      _stateService.resolveNotificationSession(
        sessions: _sessions,
        activeSessions: activeSessions,
        queueSessions: activeSessions,
        sessionId: sessionId,
      );

  Future<bool> _clearUnifiedPlaybackNotificationsOnPlatform() async {
    _stateService.unifiedNotificationSyncKey = null;
    _lastNotificationItems = const <Map<String, dynamic>>[];
    _lastNotificationMainSessionId = null;
    _taskbarPlayedTracks.clear();
    return (await _service.clearUnifiedNotifications()).isOk;
  }

  void refreshPlaybackPrivacy() {
    _stateService.unifiedNotificationSyncKey = null;
    _notificationPresentations.clear();
    if (_notificationsEnabled) {
      _requestUnifiedPlaybackNotificationFlush(runtimeChange: true);
    }
  }

  void syncPlaybackState({bool immediateUnifiedSync = false}) {
    if (!_synchronizationAttached) return;
    if (_stateService.synchronizationPaused) {
      _stateService.synchronizationPendingWhilePaused = true;
      return;
    }

    if (!_notificationsEnabled) {
      _stateService.unifiedNotificationSyncTimer?.cancel();
      _stateService.unifiedNotificationSyncTimer = null;
      _stateService.notificationProgressRefreshTimer?.cancel();
      _stateService.notificationProgressRefreshTimer = null;
      _stateService.queuedNotificationRefreshSessionId = null;
      _clearUnifiedPlaybackNotificationsOnPlatform();
      return;
    }

    if (immediateUnifiedSync) {
      _stateService.unifiedNotificationSyncTimer?.cancel();
      _stateService.unifiedNotificationSyncTimer = null;
      _requestUnifiedPlaybackNotificationFlush();
    } else {
      _scheduleUnifiedPlaybackNotificationSync();
    }
  }

  void observeTaskbarPlayback(
    PlaybackSession session, {
    required bool audible,
  }) {
    if (defaultTargetPlatform != TargetPlatform.windows ||
        !_synchronizationAttached ||
        !_notificationsEnabled) {
      return;
    }
    final previous = _playedTaskbarTrack(session, session.currentTrackPath);
    if (previous == null) _taskbarPlayedTracks.remove(session.id);
    // Record confirmed playback before notification debouncing can merge play and pause.
    if (audible &&
        session.currentTrackPath.isNotEmpty &&
        previous?.playing != true) {
      final order = ++_taskbarPlaybackOrder;
      _taskbarPlayedTracks[session.id] = (
        session: session,
        path: session.currentTrackPath,
        key: previous?.key ?? order,
        order: order,
        playing: true,
      );
      syncRuntimePlaybackState();
    } else if (previous != null &&
        previous.playing &&
        (!session.state.playing ||
            session.state.processingState == ProcessingState.completed)) {
      _taskbarPlayedTracks[session.id] = (
        session: session,
        path: previous.path,
        key: previous.key,
        order: previous.order,
        playing: false,
      );
    }
  }

  _TaskbarPlayedTrack? _playedTaskbarTrack(
    PlaybackSession session,
    String trackPath,
  ) {
    final played = _taskbarPlayedTracks[session.id];
    return played != null &&
            identical(played.session, session) &&
            played.path == trackPath
        ? played
        : null;
  }

  void _scheduleUnifiedPlaybackNotificationSync() {
    if (_stateService.unifiedNotificationSyncTimer != null ||
        _stateService.notificationActionRefreshPending) {
      return;
    }
    _stateService.unifiedNotificationSyncTimer = Timer(
      NotificationFacade._unifiedNotificationDebounceInterval,
      () {
        _stateService.unifiedNotificationSyncTimer = null;
        _requestUnifiedPlaybackNotificationFlush();
      },
    );
  }

  void _requestUnifiedPlaybackNotificationFlush({bool runtimeChange = false}) {
    if (_stateService.synchronizationPaused) {
      _stateService.synchronizationPendingWhilePaused = true;
      if (!runtimeChange) return;
    }
    _runtimeNotificationSyncPending |= runtimeChange;
    _stateService.unifiedNotificationSyncPending = true;
    if (_stateService.unifiedNotificationSyncInFlight) {
      return;
    }
    _stateService.unifiedNotificationSyncInFlight = true;
    unawaited(_flushUnifiedPlaybackNotificationState());
  }

  Future<void> _flushUnifiedPlaybackNotificationState() async {
    try {
      while (_stateService.unifiedNotificationSyncPending) {
        _stateService.unifiedNotificationSyncPending = false;
        final runtimeChange = _runtimeNotificationSyncPending;
        _runtimeNotificationSyncPending = false;
        if (_stateService.synchronizationPaused && !runtimeChange) {
          _stateService.synchronizationPendingWhilePaused = true;
          break;
        }
        final shouldShowUnifiedNotifications = _notificationsEnabled;
        final succeeded = shouldShowUnifiedNotifications
            ? await _syncUnifiedPlaybackNotifications()
            : await _clearUnifiedPlaybackNotificationsOnPlatform();
        if (!succeeded) {
          if (!shouldShowUnifiedNotifications) {
            _stateService.unifiedNotificationSyncPending =
                _stateService.unifiedNotificationSyncPending &&
                _notificationsEnabled &&
                activeSessions.isNotEmpty;
          }
          break;
        }
      }
    } finally {
      _stateService.unifiedNotificationSyncInFlight = false;
      if (_stateService.unifiedNotificationSyncPending) {
        _requestUnifiedPlaybackNotificationFlush(
          runtimeChange: _runtimeNotificationSyncPending,
        );
      } else {
        _runtimeNotificationSyncPending = false;
      }
    }
  }

  void scheduleFocusedRefresh(String sessionId, {bool immediate = false}) {
    if (_stateService.synchronizationPaused) {
      _stateService.synchronizationPendingWhilePaused = true;
      return;
    }
    if (!_notificationsEnabled) {
      _stateService.notificationProgressRefreshTimer?.cancel();
      _stateService.notificationProgressRefreshTimer = null;
      _stateService.queuedNotificationRefreshSessionId = null;
      return;
    }

    if (!isFocusedSessionId(sessionId)) {
      return;
    }

    if (_stateService.queuedNotificationRefreshSessionId != sessionId) {
      _stateService.queuedNotificationRefreshSessionId = sessionId;
    }
    if (_stateService.notificationProgressRefreshTimer != null) {
      return;
    }

    _stateService.notificationProgressRefreshTimer = Timer(
      NotificationFacade._multiSessionNotificationRefreshInterval,
      () {
        _stateService.notificationProgressRefreshTimer = null;
        final queuedSessionId =
            _stateService.queuedNotificationRefreshSessionId;
        _stateService.queuedNotificationRefreshSessionId = null;
        if (queuedSessionId == null ||
            _notificationFocusedSession?.id != queuedSessionId ||
            !_notificationsEnabled) {
          return;
        }
        if (_stateService.synchronizationPaused) {
          _stateService.queuedNotificationRefreshSessionId = queuedSessionId;
          _stateService.synchronizationPendingWhilePaused = true;
          return;
        }
        syncPlaybackState();
      },
    );
  }

  bool isFocusedSessionId(String sessionId) {
    final focusedId = _stateService.notificationFocusSessionId;
    if (focusedId != null && focusedId != sessionId) {
      return false;
    }
    return _notificationFocusedSession?.id == sessionId;
  }

  Future<bool> _syncUnifiedPlaybackNotifications() async {
    final includeExtras = !_stateService.synchronizationPaused;
    final sessionsToShow = activeSessions;
    final mainSession = _focusedSessionFrom(sessionsToShow);
    final sessionIds = sessionsToShow.map((session) => session.id).toSet();
    _notificationPresentations.removeWhere((id, _) => !sessionIds.contains(id));
    if (_taskbarPlayedTracks.isNotEmpty) {
      final sessions = _sessions;
      _taskbarPlayedTracks.removeWhere(
        (id, track) =>
            !identical(sessions[id], track.session) ||
            track.session.currentTrackPath != track.path,
      );
    }
    final payload = sessionsToShow
        .map(
          (session) => _notificationPayloadForSession(
            session,
            isMainSession: identical(session, mainSession),
            includeExtras: includeExtras,
          ),
        )
        .toList(growable: false);
    final unchangedItems =
        payload.length == _lastNotificationItems.length &&
        _notificationItemsEqual(payload, _lastNotificationItems);
    if (_stateService.unifiedNotificationSyncKey != null &&
        _lastNotificationMainSessionId == mainSession?.id &&
        unchangedItems) {
      return true;
    }
    final syncPayload = <String, dynamic>{
      if (_privatePlayback()) 'privatePlayback': true,
      'mainSessionId': mainSession?.id,
      'items': payload,
    };

    final succeeded = payload.isEmpty
        ? await _clearUnifiedPlaybackNotificationsOnPlatform()
        : (await _service.syncUnifiedNotifications(syncPayload)).isOk;
    if (!succeeded) {
      // Native calls can fail after changing power or media-control state.
      // A previous success no longer proves the platform matches any payload.
      _stateService.unifiedNotificationSyncKey = null;
      _lastNotificationItems = const <Map<String, dynamic>>[];
      _lastNotificationMainSessionId = null;
      if (_stateService.unifiedNotificationSyncPending) {
        final latestSessions = _notificationsEnabled
            ? activeSessions
            : const <PlaybackSession>[];
        final latestMainSession = _focusedSessionFrom(latestSessions);
        final latestItems = latestSessions
            .map(
              (session) => _notificationPayloadForSession(
                session,
                isMainSession: identical(session, latestMainSession),
                includeExtras: includeExtras,
              ),
            )
            .toList(growable: false);
        // Preserve a newer pause/stop request, which may have no further
        // progress events, but wait for a later refresh to retry the same state.
        _stateService.unifiedNotificationSyncPending =
            latestMainSession?.id != mainSession?.id ||
            !_notificationItemsEqual(latestItems, payload);
      }
      return false;
    }
    _stateService.unifiedNotificationSyncKey = 'synced';
    _lastNotificationItems = payload;
    _lastNotificationMainSessionId = mainSession?.id;
    return true;
  }

  static bool _notificationItemsEqual(
    List<Map<String, dynamic>> a,
    List<Map<String, dynamic>> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final left = a[i];
      final right = b[i];
      if (identical(left, right)) continue;
      if (left.length != right.length) return false;
      for (final entry in left.entries) {
        if (!right.containsKey(entry.key) || right[entry.key] != entry.value) {
          return false;
        }
      }
    }
    return true;
  }

  Map<String, dynamic> _notificationPayloadForSession(
    PlaybackSession session, {
    required bool isMainSession,
    required bool includeExtras,
  }) {
    final previous = _notificationPresentations[session.id];
    final trackPath = session.currentTrackPath;
    final coverGeneration = _coverArtworkCacheService.generation;
    final metadataChanged =
        previous == null ||
        !identical(previous.session, session) ||
        previous.trackPath != trackPath ||
        previous.coverGeneration != coverGeneration;
    final navigation = (
      queueVersion: session.queueVersion,
      queueIndex: session.currentQueueIndex,
      loopMode: session.loopMode,
    );
    final navigationChanged =
        metadataChanged || previous.navigation != navigation;
    final track = metadataChanged
        ? _notificationTrackForSession(session)
        : previous.track;
    final isVideo = track?.isVideo == true || isVideoMediaFile(trackPath);
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    _TaskbarPlayedTrack? playedTrack() =>
        isWindows && !isVideo ? _playedTaskbarTrack(session, trackPath) : null;
    bool isTaskbarCandidate() =>
        isWindows &&
        (session.isTemporary ||
            (session.state.playing && !isVideo) ||
            playedTrack() != null);
    final hidden = _privatePlayback();
    final lookupArtwork =
        !hidden &&
        includeExtras &&
        (isMainSession || isTaskbarCandidate()) &&
        (metadataChanged || !previous.artworkRequested);
    final artPath = lookupArtwork
        ? _coverArtworkCacheService.resolvedForPlaybackTrack(
            track,
            trackPath: trackPath,
          )
        : metadataChanged
        ? null
        : previous.payload['artPath'] as String?;
    // While scrolling, keep the last subtitle for this track until the
    // deferred refresh. A new track must not inherit the old text.
    final subtitle = includeExtras && !hidden
        ? _notificationSubtitleForSession(session)
        : previous?.trackPath == trackPath &&
              identical(previous?.session, session)
        ? previous!.payload['subtitle'] as String?
        : null;
    final title = metadataChanged
        ? track?.displayName ?? path.basenameWithoutExtension(trackPath)
        : previous.payload['title'];
    final taskbarTrack = playedTrack();
    final next = <String, dynamic>{
      'id': session.id,
      'title': hidden ? 'Doujin Audio' : title,
      if (!hidden && subtitle != null && subtitle.isNotEmpty) 'subtitle': subtitle,
      if (!hidden && artPath != null && artPath.isNotEmpty) 'artPath': artPath,
      'playing': session.state.playing,
      if (isWindows && isVideo) 'isVideo': true,
      if (isWindows && session.isTemporary) 'isTemporary': true,
      if (taskbarTrack != null) ...{
        'taskbarTrackKey': taskbarTrack.key,
        'taskbarPlaybackOrder': taskbarTrack.order,
      },
      'hasPrevious': navigationChanged
          ? _playbackCommands.hasAdjacent(session, forward: false)
          : previous.payload['hasPrevious'],
      'hasNext': navigationChanged
          ? _playbackCommands.hasAdjacent(session, forward: true)
          : previous.payload['hasNext'],
    };
    final previousPayload = previous?.payload;
    final payload =
        previousPayload != null &&
            previousPayload.length == next.length &&
            next.entries.every(
              (entry) => previousPayload[entry.key] == entry.value,
            )
        ? previousPayload
        : next;
    final presentation = _NotificationSessionPresentation(
      session: session,
      trackPath: trackPath,
      track: track,
      coverGeneration: coverGeneration,
      navigation: navigation,
      coverSearchKey: metadataChanged
          ? _coverArtworkCacheService.coverSearchKeyForTrack(
              track,
              trackPath: trackPath,
            )
          : previous.coverSearchKey,
      artworkRequested:
          lookupArtwork || (!metadataChanged && previous.artworkRequested),
      payload: payload,
    );
    _notificationPresentations[session.id] = presentation;
    if (lookupArtwork && artPath == null) {
      unawaited(
        _coverArtworkCacheService
            .futureForPlaybackTrack(track, trackPath: trackPath)
            .then((resolved) {
              final current = _notificationPresentations[session.id];
              if (_privatePlayback() ||
                  resolved == null ||
                  resolved.isEmpty ||
                  current == null ||
                  !identical(current.session, session) ||
                  current.trackPath != trackPath ||
                  !identical(_sessions[session.id], session) ||
                  session.currentTrackPath != trackPath ||
                  coverGeneration != _coverArtworkCacheService.generation) {
                return;
              }
              current.payload = <String, dynamic>{
                ...current.payload,
                'artPath': resolved,
              };
              if (isFocusedSessionId(session.id) || isTaskbarCandidate()) {
                syncPlaybackState();
              }
            }),
      );
    }
    return payload;
  }

  MusicTrack? _notificationTrackForSession(PlaybackSession session) {
    final trackPath = session.currentTrackPath;
    final playback = _playback;
    final resolvedPath = playback?.resolveRetargetedPath(trackPath);
    final track = session.trackForPath(trackPath, resolvedPath: resolvedPath);
    if (track != null) return track;
    final originalPath =
        playback?.originalPathForRetargeted(trackPath) ??
        (resolvedPath == null
            ? null
            : playback?.originalPathForRetargeted(resolvedPath));
    if (originalPath != null) {
      final originalTrack = session.trackForPath(originalPath);
      if (originalTrack != null) return originalTrack;
    }
    return trackByPath(trackPath);
  }

  bool isActiveCoverKey(String coverSearchKey) {
    var active = false;
    for (final session in _sessions.values) {
      final cached = _notificationPresentations[session.id];
      if (cached != null && cached.trackPath == session.currentTrackPath) {
        if (cached.coverSearchKey == coverSearchKey) {
          _notificationPresentations.remove(session.id);
          active = true;
        }
        continue;
      }
      final track = _notificationTrackForSession(session);
      if (_coverArtworkCacheService.coverSearchKeyForTrack(
            track,
            trackPath: session.currentTrackPath,
          ) ==
          coverSearchKey) {
        active = true;
      }
    }
    return active;
  }
}

final class _NotificationSessionPresentation {
  _NotificationSessionPresentation({
    required this.session,
    required this.trackPath,
    required this.track,
    required this.coverGeneration,
    required this.navigation,
    required this.coverSearchKey,
    required this.artworkRequested,
    required this.payload,
  });

  final PlaybackSession session;
  final String trackPath;
  final MusicTrack? track;
  final int coverGeneration;
  final ({int queueVersion, int queueIndex, SessionLoopMode loopMode})
  navigation;
  final String? coverSearchKey;
  final bool artworkRequested;
  Map<String, dynamic> payload;
}

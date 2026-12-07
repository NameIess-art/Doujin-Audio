part of 'notification_facade.dart';

extension NotificationFacadeSubtitles on NotificationFacade {
  void handleSubtitleTrackLoaded(String trackPath, SubtitleTrack? track) {
    if (!_notificationsEnabled) return;
    var shouldRefreshNotification = false;
    for (final session in _sessions.values) {
      if (session.currentTrackPath != trackPath) continue;
      final changed = refreshSessionSubtitle(session, syncNotification: false);
      if (changed && _notificationFocusedSession?.id == session.id) {
        shouldRefreshNotification = true;
      }
    }
    if (shouldRefreshNotification) {
      syncPlaybackState();
      _notifyNotificationChanged();
    } else if (track != null) {
      _notifyNotificationChanged();
    }
  }

  String? _notificationSubtitleForSession(PlaybackSession session) {
    if (_stateService.notificationSubtitleTrackPaths[session.id] !=
            session.currentTrackPath ||
        !_stateService.notificationSubtitleTexts.containsKey(session.id)) {
      refreshSessionSubtitle(session, syncNotification: false);
    } else if (_notificationsEnabled) {
      // Periodic notifications can observe source changes while paused.
      final (:loading, text: _) = _subtitleService.readPlaybackSubtitle(
        session.currentTrackPath,
        session.position,
      );
      unawaited(loading);
    }
    return _stateService.notificationSubtitleTexts[session.id];
  }

  bool refreshSessionSubtitle(
    PlaybackSession session, {
    Duration? position,
    bool syncNotification = true,
  }) {
    if (!_notificationsEnabled) return false;
    final trackPath = session.currentTrackPath;
    final (text: nextText, :loading) = _subtitleService.readPlaybackSubtitle(
      trackPath,
      position ?? session.position,
    );
    unawaited(loading);
    final previousText = _stateService.notificationSubtitleTexts[session.id];
    final previousTrackPath =
        _stateService.notificationSubtitleTrackPaths[session.id];
    if (previousTrackPath == trackPath && previousText == nextText) {
      return false;
    }

    _stateService.notificationSubtitleTexts[session.id] = nextText;
    _stateService.notificationSubtitleTrackPaths[session.id] = trackPath;

    if (syncNotification && _notificationFocusedSession?.id == session.id) {
      syncPlaybackState();
    }
    return true;
  }

  void clearSessionSubtitle(String sessionId) {
    _stateService.notificationSubtitleTexts.remove(sessionId);
    _stateService.notificationSubtitleTrackPaths.remove(sessionId);
  }
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../../../core/media/media_file_support.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/subtitle_parser.dart';
import '../../library/application/cover_artwork_cache_service.dart';
import '../domain/playback_mode.dart';

import 'audio_state_services.dart';
import 'playback_facade.dart';
import 'playback_notification_service.dart';
import 'playback_session.dart';
import 'playback_subtitle_service.dart';

part 'notification_facade_subtitles.dart';
part 'notification_facade_sync.dart';

typedef NotificationSessionResolver =
    PlaybackSession? Function([String? sessionId]);
typedef NotificationTrackResolver = MusicTrack? Function(String trackPath);

abstract interface class NotificationPlaybackCommands {
  bool hasAdjacent(PlaybackSession session, {required bool forward});
}

/// Owns notification synchronization state and the notification gateway.
final class NotificationFacade {
  NotificationFacade({
    required PlaybackNotificationService service,
    required NotificationCoordinatorService stateService,
  }) : _service = service,
       _stateService = stateService;

  factory NotificationFacade.create({
    required PlaybackNotificationService service,
    NotificationCoordinatorService? stateService,
  }) {
    return NotificationFacade(
      service: service,
      stateService: stateService ?? NotificationCoordinatorService(),
    );
  }

  final PlaybackNotificationService _service;
  final NotificationCoordinatorService _stateService;
  static const Duration _multiSessionNotificationRefreshInterval = Duration(
    milliseconds: 700,
  );
  static const Duration _unifiedNotificationDebounceInterval = Duration(
    milliseconds: 90,
  );
  PlaybackFacade? _playback;
  NotificationSessionResolver _resolveSession = _noopSessionResolver;
  PlaybackSession? Function() _resolveActionSession = _noopActionSession;
  Future<void> Function(PlaybackSession session) _resumeSession =
      _noopResumeSession;
  void Function(String? sessionId) _setFocusSessionId = _ignoreSessionId;
  void Function() _notify = _noop;
  void Function() _syncKeepAlive = _noop;
  void Function() _notifyNotificationChanged = _noop;
  NotificationTrackResolver _trackByPath = _noTrack;
  late NotificationPlaybackCommands _playbackCommands;
  late PlaybackSubtitleService _subtitleService;
  late CoverArtworkCacheService _coverArtworkCacheService;
  bool Function() _privatePlayback = _alwaysFalse;
  bool Function() _notificationsEnabledResolver = _alwaysFalse;
  bool _synchronizationAttached = false;
  bool _runtimeNotificationSyncPending = false;
  final Map<String, _NotificationSessionPresentation>
  _notificationPresentations = <String, _NotificationSessionPresentation>{};
  final _taskbarPlayedTracks = <String, _TaskbarPlayedTrack>{};
  int _taskbarPlaybackOrder = 0;
  List<Map<String, dynamic>> _lastNotificationItems =
      const <Map<String, dynamic>>[];
  String? _lastNotificationMainSessionId;

  Map<String, PlaybackSession> get _sessions =>
      _playback?.sessions ?? const <String, PlaybackSession>{};
  List<PlaybackSession> get activeSessions =>
      _playback?.activeSessions ?? const <PlaybackSession>[];
  bool get _notificationsEnabled => _notificationsEnabledResolver();

  MusicTrack? trackByPath(String trackPath) => _trackByPath(trackPath);

  void syncRuntimePlaybackState({bool immediateUnifiedSync = false}) {
    if (_synchronizationAttached &&
        _notificationsEnabled &&
        _stateService.synchronizationPaused) {
      _requestUnifiedPlaybackNotificationFlush(runtimeChange: true);
      return;
    }
    syncPlaybackState(immediateUnifiedSync: immediateUnifiedSync);
  }

  String? get focusedSessionId => _stateService.notificationFocusSessionId;

  void setFocusedSession(String? sessionId) {
    if (_stateService.notificationFocusSessionId == sessionId) return;
    _stateService.notificationFocusSessionId = sessionId;
    syncRuntimePlaybackState();
  }

  void clearFocusIfMatches(String sessionId) {
    if (_stateService.notificationFocusSessionId == sessionId) {
      _stateService.notificationFocusSessionId = null;
    }
  }

  void registerSessionFocus(String sessionId) {
    _stateService.notificationFocusSessionId = sessionId;
  }

  void syncPresentationState({required int activeQueueLength}) {
    _stateService.syncSlice(activeQueueLength: activeQueueLength);
  }

  void setSynchronizationPaused(bool paused) {
    if (_stateService.synchronizationPaused == paused) return;
    _stateService.synchronizationPaused = paused;
    if (paused) {
      final hasPendingSynchronization =
          _stateService.unifiedNotificationSyncTimer != null ||
          _stateService.notificationProgressRefreshTimer != null ||
          _stateService.queuedNotificationRefreshSessionId != null ||
          _stateService.unifiedNotificationSyncPending;
      if (hasPendingSynchronization) {
        _stateService.synchronizationPendingWhilePaused = true;
      }
      _stateService.unifiedNotificationSyncTimer?.cancel();
      _stateService.unifiedNotificationSyncTimer = null;
      _stateService.notificationProgressRefreshTimer?.cancel();
      _stateService.notificationProgressRefreshTimer = null;
      _stateService.queuedNotificationRefreshSessionId = null;
      return;
    }
    if (!_stateService.synchronizationPendingWhilePaused) return;
    _stateService.synchronizationPendingWhilePaused = false;
    syncPlaybackState(immediateUnifiedSync: true);
  }

  bool updateSessionSubtitle({
    required String sessionId,
    required String trackPath,
    required String? text,
    bool syncNotification = true,
  }) {
    final previousText = _stateService.notificationSubtitleTexts[sessionId];
    final previousTrackPath =
        _stateService.notificationSubtitleTrackPaths[sessionId];
    if (previousTrackPath == trackPath && previousText == text) return false;
    _stateService.notificationSubtitleTexts[sessionId] = text;
    _stateService.notificationSubtitleTrackPaths[sessionId] = trackPath;
    if (syncNotification && focusedSessionId == sessionId) {
      syncPlaybackState();
    }
    return true;
  }

  void _cancelNotificationTimers() {
    _stateService.notificationProgressRefreshTimer?.cancel();
    _stateService.notificationProgressRefreshTimer = null;
    _stateService.unifiedNotificationSyncTimer?.cancel();
    _stateService.unifiedNotificationSyncTimer = null;
    _stateService.notificationActionRefreshTimer?.cancel();
    _stateService.notificationActionRefreshTimer = null;
    _stateService.notificationActionGuardTimeout?.cancel();
    _stateService.notificationActionGuardTimeout = null;
  }

  void prepareForPersistenceReset() {
    _cancelNotificationTimers();
  }

  Future<void> resetPersistedState() async {
    _runtimeNotificationSyncPending = false;
    _stateService
      ..notificationFocusSessionId = null
      ..unifiedNotificationSyncKey = null
      ..unifiedNotificationSyncInFlight = false
      ..unifiedNotificationSyncPending = false
      ..queuedNotificationRefreshSessionId = null
      ..notificationActionRefreshPending = false;
    _stateService.notificationSubtitleTexts.clear();
    _stateService.notificationSubtitleTrackPaths.clear();
    _notificationPresentations.clear();
    _subtitleService.clear();
    _coverArtworkCacheService.invalidateAll();
    await _clearUnifiedPlaybackNotificationsOnPlatform();
    _syncKeepAlive();
    _notifyNotificationChanged();
  }

  NotificationState get state => _stateService.slice.state;
  Stream<NotificationState> get states => _stateService.slice.stream;

  void attachActions({
    required PlaybackFacade playback,
    required NotificationSessionResolver resolveSession,
    required PlaybackSession? Function() resolveActionSession,
    required Future<void> Function(PlaybackSession session) resumeSession,
    required void Function(String? sessionId) setFocusSessionId,
    required void Function() notify,
    required void Function() syncKeepAlive,
    required void Function() notifyNotificationChanged,
  }) {
    _playback ??= playback;
    _resolveSession = resolveSession;
    _resolveActionSession = resolveActionSession;
    _resumeSession = resumeSession;
    _setFocusSessionId = setFocusSessionId;
    _notify = notify;
    _syncKeepAlive = syncKeepAlive;
    _notifyNotificationChanged = notifyNotificationChanged;
  }

  void attachSynchronization({
    required NotificationPlaybackCommands playbackCommands,
    required PlaybackSubtitleService subtitles,
    required NotificationTrackResolver trackByPath,
    required CoverArtworkCacheService coverArtworkCacheService,
    required bool Function() notificationsEnabled,
    bool Function() privatePlayback = _alwaysFalse,
  }) {
    _playbackCommands = playbackCommands;
    _subtitleService = subtitles;
    _trackByPath = trackByPath;
    _coverArtworkCacheService = coverArtworkCacheService;
    _privatePlayback = privatePlayback;
    _notificationsEnabledResolver = notificationsEnabled;
    _synchronizationAttached = true;
  }

  void detachRuntime() {
    _cancelNotificationTimers();
    _runtimeNotificationSyncPending = false;
    _notificationPresentations.clear();
    _taskbarPlayedTracks.clear();
    _lastNotificationItems = const <Map<String, dynamic>>[];
    _lastNotificationMainSessionId = null;
    _playback = null;
    _resolveSession = _noopSessionResolver;
    _resolveActionSession = _noopActionSession;
    _resumeSession = _noopResumeSession;
    _setFocusSessionId = _ignoreSessionId;
    _notify = _noop;
    _syncKeepAlive = _noop;
    _notifyNotificationChanged = _noop;
    _trackByPath = _noTrack;
    _privatePlayback = _alwaysFalse;
    _notificationsEnabledResolver = _alwaysFalse;
    _synchronizationAttached = false;
  }

  Future<void> playPrimarySession() {
    return _guardAction(() async {
      final session = _resolveSession();
      if (session == null) return;
      await _resumeSession(session);
    });
  }

  Future<void> pausePrimarySession() {
    return _guardAction(() async {
      final session = _resolveActionSession();
      final playback = _playback;
      if (session == null || playback == null || !session.playbackRequested) {
        return;
      }
      _setFocusSessionId(session.id);
      await playback.pauseSessionForResume(session);
    });
  }

  Future<void> _guardSessionAction(
    PlaybackSession? Function(PlaybackFacade playback) pickSession,
    Future<void> Function(PlaybackFacade playback, PlaybackSession session)
    run, {
    bool focusSession = true,
  }) {
    return _guardAction(() async {
      final playback = _playback;
      final session = playback == null ? null : pickSession(playback);
      if (session == null || playback == null) return;
      if (focusSession) _setFocusSessionId(session.id);
      await run(playback, session);
    });
  }

  Future<void> _toggleSessionPlayPause(
    PlaybackFacade playback,
    PlaybackSession session,
  ) async {
    if (session.playbackError == null && session.playbackRequested) {
      await playback.pauseSessionForResume(session);
      return;
    }
    if (session.isLoading) return;
    await _resumeSession(session);
  }

  Future<void> togglePrimarySessionPlayPause() => _guardSessionAction(
    (_) => _resolveSession(),
    _toggleSessionPlayPause,
    focusSession: false,
  );

  Future<void> skipPrimarySessionToNext() => _guardSessionAction(
    (_) => _resolveActionSession(),
    (playback, session) => playback.seekSessionToNext(session.id),
  );

  Future<void> skipPrimarySessionToPrevious() => _guardSessionAction(
    (_) => _resolveActionSession(),
    (playback, session) => playback.seekSessionToPrev(session.id),
  );

  Future<void> toggleSessionPlayback(String sessionId) => _guardSessionAction(
    (_) => _resolveSession(sessionId),
    _toggleSessionPlayPause,
  );

  Future<void> skipSessionToPrevious(String sessionId) => _guardSessionAction(
    (playback) => playback.sessionById(sessionId),
    (playback, session) => playback.seekSessionToPrev(session.id),
  );

  Future<void> skipSessionToNext(String sessionId) => _guardSessionAction(
    (playback) => playback.sessionById(sessionId),
    (playback, session) => playback.seekSessionToNext(session.id),
  );

  Future<void> seekSession(String sessionId, Duration position) =>
      _guardSessionAction(
        (_) => _resolveSession(sessionId),
        (playback, session) => playback.seekSession(session.id, position),
      );

  Future<void> seekSessionByOffset(String sessionId, Duration offset) =>
      _guardSessionAction(
        (_) => _resolveSession(sessionId),
        (playback, session) => playback.seekSessionByOffset(session.id, offset),
      );

  Future<void> _guardAction(Future<void> Function() action) {
    return _stateService.guardNotificationAction(
      action,
      notify: _notify,
      syncNotificationState: () =>
          syncPlaybackState(immediateUnifiedSync: true),
    );
  }

  Future<void> dispose() {
    _cancelNotificationTimers();
    return _stateService.dispose();
  }
}

void _noop() {}
PlaybackSession? _noopSessionResolver([String? sessionId]) => null;
PlaybackSession? _noopActionSession() => null;
Future<void> _noopResumeSession(PlaybackSession session) async {}
bool _alwaysFalse() => false;
void _ignoreSessionId(String? sessionId) {}
MusicTrack? _noTrack(String trackPath) => null;

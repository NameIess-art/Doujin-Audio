import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart'
    show compute, defaultTargetPlatform, setEquals, TargetPlatform;
import 'package:path/path.dart' as path;

import '../../../core/immutable_collections.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/playback_media_reference.dart';
import '../../../core/network/remote_source_headers.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../asmr/domain/asmr_media_sources.dart';
import '../domain/audio_effects.dart';
import '../domain/playback_mode.dart';
import '../domain/playback_library_catalog.dart';
import '../domain/playback_track_cache.dart';
import 'native_playback_bridge.dart';
import 'native_playback_repository.dart';
import 'notification_facade.dart';
import 'playback_command_port.dart';
import 'playback_command_runner.dart';
import 'playback_facade.dart';
import 'playback_queue_resolver.dart';
import 'playback_session.dart';
import 'playback_subtitle_service.dart' show PlaybackSubtitleService;
import 'playback_track_resolver.dart';
import 'timer_facade.dart';

part 'playback_command_scope.dart';
part 'playback_command_transport.dart';
part 'playback_command_preparation.dart';
part 'playback_command_queue_sync.dart';
part 'playback_command_native_mapper.dart';
part 'playback_command_restore.dart';

typedef PlaybackNotificationSynchronizer =
    void Function({bool immediateUnifiedSync});

typedef _PlaybackCacheLeaseSignature = ({
  String? loadedPath,
  String? pendingPath,
  String? playRequestedPath,
  List<Map<String, Object?>>? queue,
  int retargetRevision,
});

/// Owns playback command serialization and native preparation coordination.
///
/// Mutable playback state remains owned by [PlaybackFacade].
final class PlaybackCommandCoordinator
    implements NotificationPlaybackCommands, PlaybackCommandPort {
  PlaybackCommandCoordinator({
    required PlaybackLibraryCatalog library,
    required PlaybackFacade playback,
    required TimerFacade timer,
    required NotificationFacade notifications,
    required bool Function() asmrPlaybackCacheEnabled,
    required PlaybackTrackResolver audioPaths,
    required PlaybackSubtitleService subtitles,
    required Future<bool> Function() activateAudioSession,
    required PlaybackTrackCache asmrPlaybackCacheService,
    required void Function() notifyPlaybackChanged,
    required PlaybackNotificationSynchronizer syncNotificationState,
    void Function()? onAudiblePlaybackChanged,
    Random? random,
  }) : _libraryFacade = library,
       _playbackFacade = playback,
       _timerFacade = timer,
       _notificationFacade = notifications,
       _asmrPlaybackCacheEnabled = asmrPlaybackCacheEnabled,
       _audioPathCoordinator = audioPaths,
       _subtitleService = subtitles,
       _activateAudioSession = activateAudioSession,
       _asmrPlaybackCacheService = asmrPlaybackCacheService,
       _notifyPlaybackChangedCallback = notifyPlaybackChanged,
       _syncNotificationStateCallback = syncNotificationState,
       _onAudiblePlaybackChanged = onAudiblePlaybackChanged,
       _random = random ?? Random() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      _subtitleTargetSubscription = _nativePlaybackRepository.subtitleTargets.listen((target) {
        _subtitleTarget = target;
        _lastPlaybackCue = null;
        _syncPlaybackSubtitle();
      });
      _subtitleService.addListener(_syncPlaybackSubtitle);
    }
  }

  final PlaybackLibraryCatalog _libraryFacade;
  final PlaybackFacade _playbackFacade;
  final TimerFacade _timerFacade;
  final NotificationFacade _notificationFacade;
  final bool Function() _asmrPlaybackCacheEnabled;
  final PlaybackTrackResolver _audioPathCoordinator;
  final PlaybackSubtitleService _subtitleService;
  final Future<bool> Function() _activateAudioSession;
  final PlaybackTrackCache _asmrPlaybackCacheService;
  final void Function() _notifyPlaybackChangedCallback;
  final PlaybackNotificationSynchronizer _syncNotificationStateCallback;
  final void Function()? _onAudiblePlaybackChanged;
  final Random _random;

  Map<String, PlaybackSession> get _sessions => _playbackFacade.sessions;
  NativePlaybackRepository get _nativePlaybackRepository =>
      _playbackFacade.nativeRepository;
  PlaybackCommandRunner get _playbackCommandRunner =>
      _playbackFacade.commandRunner;
  bool _isRegisteredSession(PlaybackSession session) =>
      _playbackFacade.isRegisteredSession(session);
  List<PlaybackSession> get activeSessions => _playbackFacade.activeSessions;

  Future<bool> _activateAudioSessionForPlayback() => _activateAudioSession();
  void _notifyPlaybackChanged([String? sessionId]) {
    final session = sessionId == null ? null : _sessions[sessionId];
    if (session != null) _syncActivePlaybackCacheLease(session);
    _playbackFacade.publishSessionState(sessionId);
    _notifyPlaybackChangedCallback();
  }

  void _syncNotificationState({bool immediateUnifiedSync = false}) =>
      _syncNotificationStateCallback(
        immediateUnifiedSync: immediateUnifiedSync,
      );

  final Map<String, CachePathLease> _activePlaybackCacheLeases = {};
  final Map<
    String,
    ({_PlaybackCacheLeaseSignature signature, Set<String> keys})
  >
  _activePlaybackCachePaths = {};
  final Map<String, ({String trackPath, String playedPath})>
  _automaticPlaybackCacheTracks = {};
  final _audibleTrackPaths = <String, String>{};
  StreamSubscription<PlaybackSubtitleTarget?>? _subtitleTargetSubscription;
  PlaybackSubtitleTarget? _subtitleTarget;
  ({String? text})? _lastPlaybackCue;

  void _syncPlaybackSubtitle() {
    final target = _subtitleTarget;
    if (target == null) return;
    final session = _sessions[target.sessionId];
    if (session == null || session.isDisposed) return;
    final trackPath = session.currentTrackPath;
    if (trackPath != target.path &&
        session.loadedPath != target.path &&
        _playbackFacade.resolveRetargetedPath(trackPath) != target.path) {
      return;
    }
    final (:text, :loading) = _subtitleService.readPlaybackSubtitle(trackPath, session.position);
    unawaited(loading);
    if (_lastPlaybackCue == (text: text)) return;
    _lastPlaybackCue = (text: text);
    unawaited(_nativePlaybackRepository.updatePlaybackSubtitle(target, text));
  }
  final _lastSyncedNativeArtwork =
      <String, ({String path, String? artUri})>{};
  final _nativeSnapshotsWaitingForQueue =
      <PlaybackSession, NativePlaybackSnapshot>{};

  void releaseSessionResources(String sessionId) {
    if (_audibleTrackPaths.remove(sessionId) != null) {
      _onAudiblePlaybackChanged?.call();
    }
    _lastSyncedNativeArtwork.remove(sessionId);
    _automaticPlaybackCacheTracks.remove(sessionId);
    _asmrPlaybackCacheService.releaseOwner(sessionId);
    unawaited(_timerFacade.clearTimerPauseForManualStop(sessionId));
    _activePlaybackCacheLeases.remove(sessionId)?.release();
    _activePlaybackCachePaths.remove(sessionId);
  }

  Future<void> dispose() async {
    _subtitleService.removeListener(_syncPlaybackSubtitle);
    await _subtitleTargetSubscription?.cancel();
    for (final lease in _activePlaybackCacheLeases.values) {
      lease.release();
    }
    _activePlaybackCacheLeases.clear();
    _activePlaybackCachePaths.clear();
    _automaticPlaybackCacheTracks.clear();
    _audibleTrackPaths.clear();
    _lastSyncedNativeArtwork.clear();
    _nativeSnapshotsWaitingForQueue.clear();
    await _asmrPlaybackCacheService.dispose();
  }

  void synchronizePlaybackCacheRequests() {
    for (final session in _sessions.values) {
      _syncAutomaticPlaybackCache(session);
    }
  }

  void _syncActivePlaybackCacheLease(PlaybackSession session) {
    _syncAutomaticPlaybackCache(session);
    final signature = (
      loadedPath: session.loadedPath,
      pendingPath: session.pendingNativeTrackPath,
      playRequestedPath: session.playbackRequested
          ? session.currentTrackPath
          : null,
      queue: session.nativePlaybackQueueCache,
      retargetRevision: _playbackFacade.retargetRevision,
    );
    final previous = _activePlaybackCachePaths[session.id];
    if (previous?.signature == signature) return;
    final paths = <String, String>{};
    for (final candidate in <String?>[
      signature.loadedPath,
      signature.pendingPath,
      signature.playRequestedPath,
      // Native queue advancement can open these without another Dart prepare.
      if (signature.loadedPath != null || signature.pendingPath != null)
        for (final item in signature.queue ?? const []) item['path'] as String?,
    ]) {
      if (candidate == null || candidate.isEmpty) continue;
      final resolved = _playbackFacade.resolveRetargetedPath(candidate);
      if (resolved.contains('://')) continue;
      paths[PathMatcher.equivalenceKey(resolved)] = resolved;
    }
    final keys = paths.keys.toSet();
    _activePlaybackCachePaths[session.id] = (signature: signature, keys: keys);
    if (setEquals(previous?.keys, keys)) return;
    final replacement = paths.isEmpty
        ? null
        : AppCacheService.protectPaths(paths.values);
    _activePlaybackCacheLeases.remove(session.id)?.release();
    if (replacement != null) {
      _activePlaybackCacheLeases[session.id] = replacement;
    }
  }

  String? resolvedPlaybackCoverPathForTrack(
    MusicTrack? track, {
    String? trackPath,
  }) => _libraryFacade.resolvedPlaybackCoverPathForTrack(
    track,
    trackPath: trackPath,
  );

  Future<String?> _resolveNotificationCoverPathForTrack(
    MusicTrack? track, {
    String? trackPath,
  }) => _libraryFacade.playbackCoverPathFutureForTrack(
    track,
    trackPath: trackPath,
  );

  void syncNativePlaybackArtwork() {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    for (final session in _sessions.values) {
      final loadedPath = session.loadedPath;
      if (loadedPath == null || loadedPath.isEmpty) continue;
      final track = sessionTrackForPath(session, session.currentTrackPath);
      final coverPath = resolvedPlaybackCoverPathForTrack(
        track,
        trackPath: session.currentTrackPath,
      );
      final artUri = _nativeArtworkUri(coverPath, track?.remoteCoverUrl);
      final next = (path: loadedPath, artUri: artUri?.toString());
      if (_lastSyncedNativeArtwork[session.id] == next) continue;
      _lastSyncedNativeArtwork[session.id] = next;
      unawaited(
        _nativePlaybackRepository.updateArtwork(
          session.id,
          path: loadedPath,
          artUri: artUri,
        ),
      );
    }
  }

  bool _refreshNotificationSubtitleForSession(
    PlaybackSession session, {
    Duration? position,
    bool syncNotification = true,
  }) {
    final trackPath = session.currentTrackPath;
    final (text: nextText, :loading) = _subtitleService.readPlaybackSubtitle(
      trackPath,
      position ?? session.position,
      automatic: false,
    );
    unawaited(loading);
    return _notificationFacade.updateSessionSubtitle(
      sessionId: session.id,
      trackPath: trackPath,
      text: nextText,
      syncNotification: syncNotification,
    );
  }

  @override
  Future<bool> prepareSession(
    PlaybackSession session, {
    required String nextPath,
    bool autoPlay = true,
    bool forceStartAtZero = false,
    bool showLoading = true,
    int? targetQueueIndex,
  }) => prepareAndPlay(
    session,
    nextPath: nextPath,
    autoPlay: autoPlay,
    forceStartAtZero: forceStartAtZero,
    showLoading: showLoading,
    targetQueueIndex: targetQueueIndex,
  );

  @override
  Future<bool> startSession(
    PlaybackSession session, {
    required bool shouldStartTriggerCountdown,
    double? initialFadeMultiplier,
  }) => _startSessionPlayback(
    session,
    shouldStartTriggerCountdown: shouldStartTriggerCountdown,
    initialFadeMultiplier: initialFadeMultiplier,
  );

  @override
  Future<bool> pauseSession(PlaybackSession session) =>
      _pauseSessionPlayback(session);

  void handleSessionPositionChanged(
    PlaybackSession session,
    Duration position,
  ) {
    if (_subtitleTarget?.sessionId == session.id) _syncPlaybackSubtitle();
    if (_timerFacade.stopsAfterCurrentTrack(session.id) &&
        session.duration != null &&
        session.duration! > Duration.zero) {
      final remaining = session.duration! - position;
      _timerFacade.applyTrackEndFade(
        session.id,
        (remaining.inMilliseconds / 15000.0).clamp(0.0, 1.0),
      );
    }
  }

  @override
  PlaybackAdvanceResult? resolveAdvance(
    PlaybackSession session, {
    required bool forward,
    bool manualAdvance = false,
  }) => _nextPathFor(session, forward: forward, manualAdvance: manualAdvance);

  @override
  bool hasAdjacent(PlaybackSession session, {required bool forward}) =>
      _hasAdjacentPathFor(session, forward: forward);

  @override
  void handleNativeSnapshot(NativePlaybackSnapshot snapshot) {
    if (snapshot.audioDeviceDisconnectedSessionIds.isNotEmpty) {
      _handleNativePlaybackSnapshot(snapshot);
      return;
    }
    final session = _sessions[snapshot.sessionId];
    if (session != null &&
        (_nativeSnapshotsWaitingForQueue.containsKey(session) ||
            (session.queueLoadingRequired &&
                (snapshot.playWhenReady ||
                    snapshot.processingState != 'idle')))) {
      unawaited(_applyNativeSnapshotAfterQueueLoad(session, snapshot));
      return;
    }
    _handleNativePlaybackSnapshot(snapshot);
  }

  @override
  int? nativePlaybackQueueStartIndexFor(
    PlaybackSession session, {
    required String currentPath,
  }) => _nativePlaybackQueueStartIndexFor(session, currentPath: currentPath);

  Future<void> synchronizePausedRecovery(PlaybackSession session) async {
    bool isCold() =>
        _isRegisteredSession(session) &&
        session.loadedPath == null &&
        !session.playbackRequested &&
        !session.effectivePlaying &&
        !session.isLoading;
    if (defaultTargetPlatform != TargetPlatform.android || !isCold()) return;
    final currentPath = _playbackFacade.resolveRetargetedPath(
      session.currentTrackPath,
    );
    final queueVersion = session.queueVersion;
    final generation = session.loadGeneration;
    final emptyQueue =
        session.isPlaybackQueue &&
        session.playbackQueue!.expandedTracks.isEmpty &&
        !session.hasDetachedQueueTrack;
    final queue = currentPath.isEmpty || emptyQueue
        ? const <Map<String, Object?>>[]
        : await nativePlaybackQueueFor(session, currentPath: currentPath);
    if (!isCold() ||
        session.queueVersion != queueVersion ||
        session.loadGeneration != generation ||
        _playbackFacade.resolveRetargetedPath(session.currentTrackPath) !=
            currentPath) {
      return;
    }
    if (queue.isEmpty) {
      final removed = await _nativePlaybackRepository.removeSession(session.id);
      if (removed.isFailure) throw StateError(removed.errorOrNull!);
      return;
    }
    final startIndex = nativePlaybackQueueStartIndexFor(
      session,
      currentPath: currentPath,
    );
    final current = queue[(startIndex ?? 0).clamp(0, queue.length - 1)];
    final artUri = current['artUri'] as String?;
    final result = await _nativePlaybackRepository.prepareSession(
      sessionId: session.id,
      isTemporary: session.isTemporary,
      uri: Uri.parse(current['uri'] as String),
      title: current['title'] as String,
      path: currentPath,
      subtitle: current['subtitle'] as String?,
      artUri: artUri == null ? null : Uri.parse(artUri),
      startPosition: session.state.processingState == ProcessingState.completed
          ? Duration.zero
          : session.lastKnownPosition,
      volume: session.volume,
      speed: session.speed,
      audioEffects: NativeAudioEffects(
        state: session.audioEffects,
        channelSwapEnabled: session.channelSwapEnabled,
      ),
      repeatOne: session.loopMode == SessionLoopMode.single,
      queue: queue,
      queueStartIndex: startIndex,
      repeatAll:
          session.loopMode != SessionLoopMode.single &&
          !session.loopMode.isOneShot,
      shuffle: session.loopMode.isShuffle,
      candidateUris: candidatePlaybackUrisForTrack(
        sessionTrackForPath(session, currentPath),
      ),
      deferPlayerCreation: true,
    );
    if (result.isFailure) throw StateError(result.errorOrNull!);
  }
}

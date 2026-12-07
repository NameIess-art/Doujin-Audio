import '../../../core/media/music_track.dart';
import '../../../core/media/time_segment_label.dart';
import 'audio_effects.dart';
import 'playback_queue.dart';

final class PersistedPlaybackSession {
  PersistedPlaybackSession({
    required this.id,
    required this.trackPath,
    this.isTemporary = false,
    required this.loopModeIndex,
    required this.volume,
    this.speed = 1,
    required this.positionMs,
    required this.durationMs,
    required this.customQueueTracks,
    this.playbackQueue,
    this.currentQueueIndex = 0,
    required this.channelSwapEnabled,
    AudioEffectsState? audioEffects,
    required this.sortOrder,
    this.createdAtMs,
    this.updatedAtMs,
    this.lastPlayedAtMs,
  }) : audioEffects = audioEffects ?? AudioEffectsState.flat;

  final String id;
  final String trackPath;
  final bool isTemporary;
  final int loopModeIndex;
  final double volume;
  final double speed;
  final int positionMs;
  final int durationMs;
  final List<MusicTrack>? customQueueTracks;
  final PlaybackQueueDefinition? playbackQueue;
  final int currentQueueIndex;
  final bool channelSwapEnabled;
  final AudioEffectsState audioEffects;
  final int sortOrder;
  final int? createdAtMs;
  final int? updatedAtMs;
  final int? lastPlayedAtMs;

  PersistedPlaybackSession withQueue(
    PlaybackQueueDefinition? queue,
    List<MusicTrack>? customTracks,
  ) => PersistedPlaybackSession(
    id: id,
    trackPath: trackPath,
    isTemporary: isTemporary,
    loopModeIndex: loopModeIndex,
    volume: volume,
    speed: speed,
    positionMs: positionMs,
    durationMs: durationMs,
    customQueueTracks: customTracks,
    playbackQueue: queue,
    currentQueueIndex: currentQueueIndex,
    channelSwapEnabled: channelSwapEnabled,
    audioEffects: audioEffects,
    sortOrder: sortOrder,
    createdAtMs: createdAtMs,
    updatedAtMs: updatedAtMs,
    lastPlayedAtMs: lastPlayedAtMs,
  );
}

abstract interface class PlaybackPersistenceRepository {
  Future<List<PersistedPlaybackSession>> loadAllSessions();

  /// Updates one session, retaining its stored queue or effects when excluded.
  /// With [includeQueue] disabled, [queueEntryPositions] updates entry positions
  /// in the same write as the current playback index.
  Future<void> upsertSession(
    PersistedPlaybackSession session, {
    bool includeQueue = true,
    bool includeEffects = true,
    Map<String, int>? queueEntryPositions,
  });
  Future<void> deleteSessions(List<String> sessionIds);
  Future<void> updateSessionOrder(List<String> sessionIds);
  Future<void> upsertSessionPlaybackStates(
    List<PersistedPlaybackSession> sessions,
  );
  Future<void> updateTrackPlaybackHistory(List<MusicTrack> tracks);
  Future<List<TimeSegmentLabel>> loadTimeSegmentLabels(String trackKey);
  Future<void> upsertTimeSegmentLabel(TimeSegmentLabel label);
  Future<void> deleteTimeSegmentLabel(String id);
}

/// Indexed storage for session summaries and independently persisted queues.
abstract interface class PlaybackQueueStorage {
  Future<
    List<
      ({
        PersistedPlaybackSession session,
        MusicTrack? currentTrack,
        bool requiresQueueLoad,
      })
    >
  >
  loadSessionSummaries();
  Future<PersistedPlaybackSession?> loadSessionQueue(String sessionId);
  Future<PlaybackQueueEntry?> loadQueueEntry(String sessionId, String entryId);
  Future<List<PlaybackQueueEntryPreview>> loadQueueEntryPage(
    String sessionId, {
    required int start,
    required int limit,
  });
  Future<Set<String>> loadQueueContentUris();
  Future<Set<String>> findQueuesReferencingPath(String path);
  Future<void> upsertSessionDelta(
    PersistedPlaybackSession session, {
    required PersistedPlaybackSession previous,
    required bool includeQueue,
    required bool includeEffects,
    bool includeSessionState = true,
  });
}

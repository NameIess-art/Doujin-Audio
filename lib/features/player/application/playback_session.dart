import 'dart:async';

import 'package:meta/meta.dart';

import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/immutable_collections.dart';
import '../domain/audio_effects.dart';
import '../domain/playback_mode.dart';
import '../domain/playback_queue.dart';
import 'native_playback_bridge.dart';
import 'playback_queue_resolver.dart';

@immutable
class PlaybackPositionSample {
  const PlaybackPositionSample({
    required this.position,
    required this.duration,
    required this.bufferedPosition,
    this.isDiscontinuous = false,
  });

  final Duration position;
  final Duration? duration;
  final Duration bufferedPosition;
  final bool isDiscontinuous;

  PlaybackPositionSample copyWith({
    Duration? position,
    Object? duration = _durationUnchanged,
    Duration? bufferedPosition,
  }) {
    return PlaybackPositionSample(
      position: position ?? this.position,
      duration: identical(duration, _durationUnchanged)
          ? this.duration
          : duration as Duration?,
      bufferedPosition: bufferedPosition ?? this.bufferedPosition,
      isDiscontinuous: isDiscontinuous,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PlaybackPositionSample &&
        other.position == position &&
        other.duration == duration &&
        other.bufferedPosition == bufferedPosition &&
        other.isDiscontinuous == isDiscontinuous;
  }

  @override
  int get hashCode =>
      Object.hash(position, duration, bufferedPosition, isDiscontinuous);
}

const Object _durationUnchanged = Object();

typedef PlaybackStateTransition = ({
  PlayerState state,
  PlayerState previousState,
});

class PlaybackSession {
  static const loadingIndicatorThreshold = Duration(milliseconds: 400);

  PlaybackSession({
    required this.id,
    required this.currentTrackPath,
    required this.loopMode,
    required this.nonSingleLoopMode,
    required this.volume,
    required this.createdAt,
    required this.state,
    this.lastPlayedAt,
    List<MusicTrack>? customQueueTracks,
    PlaybackQueueDefinition? playbackQueue,
    this.currentQueueIndex = 0,
    this.isTemporary = false,
    this.queueLoadingRequired = false,
    this.persistedCurrentTrack,
  }) : _customQueueTracks = customQueueTracks == null
           ? null
           : immutableList(customQueueTracks),
       _playbackQueue = playbackQueue {
    hasDetachedQueueTrack =
        playbackQueue != null &&
        customQueueTracks != null &&
        customQueueTracks.length == playbackQueue.trackCount + 1 &&
        customQueueTracks.isNotEmpty;
  }

  final String id;
  bool queueLoadingRequired;
  MusicTrack? persistedCurrentTrack;
  bool isTemporary;
  bool nativeStopAfterCurrentTrack = false;
  bool completedByTrackStop = false;
  final DateTime createdAt;
  DateTime? lastPlayedAt;
  final List<StreamSubscription<dynamic>> subscriptions = [];
  final StreamController<PlaybackStateTransition> _stateTransitionController =
      StreamController<PlaybackStateTransition>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationController =
      StreamController<Duration?>.broadcast();
  final StreamController<PlaybackPositionSample> _progressController =
      StreamController<PlaybackPositionSample>.broadcast();
  Timer? _loadingIndicatorTimer;
  bool _suppressTransientLoading = false;
  int _queueVersion = 0;
  int get queueVersion => _queueVersion;

  Map<String, MusicTrack>? _trackPathMap;

  List<MusicTrack>? _customQueueTracks;
  List<MusicTrack>? get customQueueTracks => _customQueueTracks;
  set customQueueTracks(List<MusicTrack>? tracks) {
    if (identical(_customQueueTracks, tracks)) return;
    _customQueueTracks = tracks == null ? null : immutableList(tracks);
    _queueVersion++;
    _trackPathMap = null;
    clearNativePlaybackQueueCache();
  }

  PlaybackQueueDefinition? _playbackQueue;
  PlaybackQueueDefinition? get playbackQueue => _playbackQueue;
  set playbackQueue(PlaybackQueueDefinition? queue) {
    if (identical(_playbackQueue, queue)) return;
    final entriesChanged = !identical(_playbackQueue?.entries, queue?.entries);
    _playbackQueue = queue;
    if (!entriesChanged) return;
    _queueVersion++;
    _trackPathMap = null;
    clearNativePlaybackQueueCache();
  }

  Map<String, MusicTrack> get _trackMap {
    final existing = _trackPathMap;
    if (existing != null) return existing;
    final map = <String, MusicTrack>{};
    for (final track in _customQueueTracks ?? const <MusicTrack>[]) {
      map[PathMatcher.equivalenceKey(track.path)] = track;
    }
    final queue = _playbackQueue;
    if (queue != null) {
      for (final entry in queue.entries) {
        for (final track in entry.tracks) {
          map.putIfAbsent(PathMatcher.equivalenceKey(track.path), () => track);
        }
      }
    }
    return _trackPathMap = map;
  }

  MusicTrack? trackForPath(String trackPath, {String? resolvedPath}) {
    if (trackPath.isEmpty) return null;
    final tracks = _customQueueTracks;
    final current = queueLoadingRequired
        ? persistedCurrentTrack
        : tracks != null &&
              currentQueueIndex >= 0 &&
              currentQueueIndex < tracks.length
        ? tracks[currentQueueIndex]
        : _playbackQueue?.trackAt(currentQueueIndex);
    if (current != null &&
        (PathMatcher.equalsNormalized(current.path, trackPath) ||
            (resolvedPath != null &&
                PathMatcher.equalsNormalized(current.path, resolvedPath)))) {
      return current;
    }
    final map = _trackMap;
    final direct = map[PathMatcher.equivalenceKey(trackPath)];
    if (direct != null) return direct;
    if (resolvedPath != null &&
        resolvedPath.isNotEmpty &&
        resolvedPath != trackPath) {
      final resolved = map[PathMatcher.equivalenceKey(resolvedPath)];
      if (resolved != null) return resolved;
    }
    return null;
  }

  int currentQueueIndex;
  // The runtime may retain a removed current occurrence until it advances.
  bool hasDetachedQueueTrack = false;
  bool get isPlaybackQueue => playbackQueue != null;
  String currentTrackPath;
  String? loadedPath;
  String? _pendingNativeTrackPath;
  SessionLoopMode loopMode;
  SessionLoopMode nonSingleLoopMode;
  double volume;
  double? volumeBeforeMute;
  int volumeCommandGeneration = 0;
  Future<void>? volumeCommandCompletion;
  double? queuedVolume;
  bool queuedVolumePersist = false;
  bool queuedVolumeNotify = false;
  Completer<bool>? queuedVolumeCompleter;
  double? confirmedVolume;
  double? pendingVolume;
  bool channelSwapEnabled = false;
  bool _isLoading = false;
  bool _isPlaybackStarting = false;
  int _loadGeneration = 0;
  int _playbackCommandGeneration = 0;
  int _transportCommandId = 0;
  bool? _pendingPlayingIntent;
  int _lastHandledCompletionGeneration = -1;
  bool _isAdvancingAfterCompletion = false;
  int? nativePlaybackQueueBaseKey;
  int? nativePlaybackQueueCacheKey;
  int? nativePlaybackQueueValidatedEvictionGen;
  int? syncedNativeQueueBaseKey;
  List<Map<String, Object?>>? nativePlaybackQueueCache;
  int? nativePlaybackQueueScopeCacheKey;
  PlaybackQueueScope? nativePlaybackQueueScopeCache;
  Future<List<Map<String, Object?>>?>? nativePlaybackQueueFuture;

  void clearNativePlaybackQueueCache() {
    nativePlaybackQueueBaseKey = null;
    nativePlaybackQueueCacheKey = null;
    nativePlaybackQueueValidatedEvictionGen = null;
    syncedNativeQueueBaseKey = null;
    nativePlaybackQueueCache = null;
  }

  Duration lastKnownPosition = Duration.zero;
  Duration? duration;
  Duration bufferedPosition = Duration.zero;
  double speed = 1.0;
  int speedCommandGeneration = 0;
  Future<void>? speedCommandCompletion;
  double? queuedSpeed;
  bool queuedSpeedPersist = false;
  bool queuedSpeedNotify = false;
  Completer<void>? queuedSpeedCompleter;
  Future<bool>? temporarySpeedCommand;
  double? temporarySpeed;
  double? confirmedSpeed;
  // Ignore older snapshots until native reports the requested speed.
  double? pendingSpeed;
  AudioEffectsState audioEffects = AudioEffectsState.flat;
  NativeAudioEffects? pendingNativeAudioEffects;
  NativeAudioEffects? confirmedNativeAudioEffects;
  int audioEffectsSyncRevision = 0;
  Future<void>? audioEffectsSyncFuture;
  String audioEffectsSyncErrorLabel = 'setAudioEffects';
  EqCapabilities eqCapabilities = EqCapabilities.unsupported;
  double nativeBoostGain = 1.0;
  int lastPersistedPositionBucket = 0;
  PlayerState state;
  String? _playbackError;
  bool isDisposed = false;
  Future<void>? _shutdownFuture;

  String? get pendingNativeTrackPath => _pendingNativeTrackPath;
  bool get isLoading => _isLoading;
  bool get isPlaybackStarting => _isPlaybackStarting;
  int get loadGeneration => _loadGeneration;
  int get playbackCommandGeneration => _playbackCommandGeneration;
  int get transportCommandId => _transportCommandId;
  bool? get pendingPlayingIntent => _pendingPlayingIntent;
  int get lastHandledCompletionGeneration => _lastHandledCompletionGeneration;
  bool get isAdvancingAfterCompletion => _isAdvancingAfterCompletion;
  String? get playbackError => _playbackError;

  Stream<PlaybackStateTransition> get stateTransitionStream =>
      _stateTransitionController.stream;
  Stream<Duration> get positionStream => _positionController.stream;
  Stream<Duration?> get durationStream => _durationController.stream;
  Stream<PlaybackPositionSample> get progressStream =>
      _progressController.stream;
  Duration get position => lastKnownPosition;
  bool get effectivePlaying => _pendingPlayingIntent ?? state.playing;
  bool get playbackRequested =>
      _pendingPlayingIntent ?? (_isPlaybackStarting || state.playing);
  bool get isPlaybackLoading {
    final processingState = state.processingState;
    return !_suppressTransientLoading &&
        (_isLoading ||
            _isPlaybackStarting ||
            processingState == ProcessingState.loading ||
            processingState == ProcessingState.buffering);
  }

  bool get hasPendingAudioEffectsSync => pendingNativeAudioEffects != null;

  ({int generation, bool changed}) beginPreparation({
    required bool showLoading,
    required bool autoPlay,
  }) {
    if (isDisposed) return (generation: _loadGeneration, changed: false);
    final wasPlaybackLoading = isPlaybackLoading;
    final changed =
        (showLoading && !_isLoading) || (autoPlay && !_isPlaybackStarting);
    _loadGeneration++;
    if (showLoading) _isLoading = true;
    if (autoPlay) _isPlaybackStarting = true;
    if (showLoading || autoPlay) beginLoadingIndicatorThreshold();
    return (
      generation: _loadGeneration,
      changed: changed || wasPlaybackLoading != isPlaybackLoading,
    );
  }

  bool isPreparationCurrent(int generation) =>
      !isDisposed && _loadGeneration == generation;

  bool markNativePreparation(int generation, String? path) {
    if (!isPreparationCurrent(generation) || _pendingNativeTrackPath == path) {
      return false;
    }
    _pendingNativeTrackPath = path;
    return true;
  }

  bool finishPreparation(
    int generation, {
    required bool prepared,
    required bool autoPlay,
    String? error,
  }) {
    if (!isPreparationCurrent(generation)) return false;
    final changed =
        _pendingNativeTrackPath != null ||
        _isLoading ||
        _isAdvancingAfterCompletion ||
        (!prepared && autoPlay && _isPlaybackStarting) ||
        (error != null && _playbackError != error);
    _pendingNativeTrackPath = null;
    _isLoading = false;
    _isAdvancingAfterCompletion = false;
    if (!prepared && autoPlay) _isPlaybackStarting = false;
    if (error != null) _playbackError = error;
    return changed;
  }

  bool cancelPlaybackStart(int generation) {
    if (!isPreparationCurrent(generation) || !_isPlaybackStarting) return false;
    _isPlaybackStarting = false;
    return true;
  }

  bool invalidatePreparation() {
    if (isDisposed) return false;
    _loadGeneration++;
    final changed =
        _isLoading ||
        _isPlaybackStarting ||
        _isAdvancingAfterCompletion ||
        _pendingNativeTrackPath != null;
    _isLoading = false;
    _isPlaybackStarting = false;
    _isAdvancingAfterCompletion = false;
    _pendingNativeTrackPath = null;
    return changed;
  }

  bool beginCompletionAdvance({
    required int commandGeneration,
    bool markHandled = false,
  }) {
    if (isDisposed ||
        commandGeneration != _playbackCommandGeneration ||
        (markHandled &&
            _lastHandledCompletionGeneration == commandGeneration)) {
      return false;
    }
    final changed = !_isLoading || !_isAdvancingAfterCompletion;
    beginLoadingIndicatorThreshold();
    _isLoading = true;
    _isAdvancingAfterCompletion = true;
    if (markHandled) _lastHandledCompletionGeneration = commandGeneration;
    return changed;
  }

  bool finishCompletionAdvance({
    required int commandGeneration,
    required int preparationGeneration,
    String? error,
  }) {
    // A new preparation may begin before it issues its transport command.
    if (!isPreparationCurrent(preparationGeneration) ||
        commandGeneration != _playbackCommandGeneration) {
      return false;
    }
    final changed =
        _isLoading ||
        _isAdvancingAfterCompletion ||
        (error != null && _playbackError != error);
    _isLoading = false;
    _isAdvancingAfterCompletion = false;
    if (error != null) _playbackError = error;
    return changed;
  }

  bool reconcilePlaybackState() {
    if (isDisposed) return false;
    var changed = false;
    if (!state.playing &&
        !_isLoading &&
        _pendingPlayingIntent != true &&
        (state.processingState == ProcessingState.idle ||
            state.processingState == ProcessingState.completed)) {
      changed = _isPlaybackStarting;
      _isPlaybackStarting = false;
    }
    if (state.processingState != ProcessingState.completed) {
      changed = changed || _isAdvancingAfterCompletion;
      _isAdvancingAfterCompletion = false;
    }
    return changed;
  }

  bool confirmPaused() {
    if (isDisposed) return false;
    final changed = state.playing || _isLoading || _isPlaybackStarting;
    setOptimisticState(playing: false);
    _pendingPlayingIntent = null;
    _isLoading = false;
    _isPlaybackStarting = false;
    return changed;
  }

  bool applyNativeSnapshot(NativePlaybackSnapshot snapshot) {
    if (isDisposed) return false;
    if (snapshot.sessionId != id) return false;
    final snapshotCommandId = snapshot.transportCommandId;
    if (snapshotCommandId != null && snapshotCommandId < _transportCommandId) {
      return false;
    }
    if (snapshotCommandId == null && _pendingPlayingIntent != null) {
      return false;
    }
    if (snapshotCommandId != null && snapshotCommandId > _transportCommandId) {
      _transportCommandId = snapshotCommandId;
      _playbackCommandGeneration = snapshotCommandId;
      _pendingPlayingIntent = null;
      _isPlaybackStarting = false;
    }
    _playbackError = snapshot.error;
    final wasStoppingAtTrackEnd = nativeStopAfterCurrentTrack;
    nativeStopAfterCurrentTrack = snapshot.stopAfterCurrentTrack;
    final nativeProcessingState = _nativeProcessingState(
      snapshot.processingState,
    );
    if (nativeProcessingState != ProcessingState.completed) {
      completedByTrackStop = false;
    } else if (snapshot.stopAfterCurrentTrack || wasStoppingAtTrackEnd) {
      completedByTrackStop = true;
    }
    final hasLoadedSource =
        snapshot.playWhenReady ||
        (nativeProcessingState != ProcessingState.idle &&
            nativeProcessingState != ProcessingState.completed);
    final pendingIntent = _pendingPlayingIntent;
    final confirmsPendingIntent =
        pendingIntent != null && pendingIntent == snapshot.playWhenReady;
    // An external pause can cancel a start without issuing a new command ID.
    final playbackStartCancelled =
        pendingIntent == true &&
        snapshotCommandId == _transportCommandId &&
        !snapshot.playWhenReady &&
        !snapshot.playing;
    if (snapshot.error != null ||
        confirmsPendingIntent ||
        playbackStartCancelled) {
      _pendingPlayingIntent = null;
      _isPlaybackStarting = false;
    }
    if (snapshot.error != null ||
        playbackStartCancelled ||
        (confirmsPendingIntent && pendingIntent == false)) {
      _loadingIndicatorTimer?.cancel();
      _loadingIndicatorTimer = null;
      _suppressTransientLoading = false;
    }
    var effectivePlaying = snapshot.playWhenReady;
    var effectiveProcessingState = nativeProcessingState;
    final nextState = PlayerState(effectivePlaying, effectiveProcessingState);
    if (state != nextState) {
      final previousState = state;
      state = nextState;
      _stateTransitionController.add((
        state: nextState,
        previousState: previousState,
      ));
    }
    final nativePath = snapshot.resolvedPath;
    final trackChanged =
        nativePath != null &&
        nativePath.isNotEmpty &&
        !PathMatcher.equalsNormalized(currentTrackPath, nativePath);
    _applyProgress(
      snapshot.position,
      snapshot.duration,
      snapshot.bufferedPosition,
      clearDuration: trackChanged,
    );
    if (nativePath != null && nativePath.isNotEmpty) {
      currentTrackPath = nativePath;
      loadedPath = hasLoadedSource ? nativePath : null;
    }
    currentQueueIndex = snapshot.queueIndex;
    if (pendingVolume != null &&
        (pendingVolume! - snapshot.volume).abs() < 0.001) {
      pendingVolume = null;
    }
    if (pendingVolume == null && (volume - snapshot.volume).abs() >= 0.001) {
      volume = snapshot.volume;
    }
    if (pendingVolume == null && volumeCommandCompletion == null) {
      confirmedVolume = snapshot.volume;
    }
    if (pendingSpeed != null &&
        (pendingSpeed! - snapshot.speed).abs() < 0.001) {
      pendingSpeed = null;
    }
    if (pendingSpeed == null && (speed - snapshot.speed).abs() >= 0.001) {
      speed = snapshot.speed;
    }
    if (pendingSpeed == null && speedCommandCompletion == null) {
      confirmedSpeed = snapshot.speed;
    }
    if (!hasPendingAudioEffectsSync && snapshot.hasAudioEffectsPayload) {
      audioEffects = snapshot.audioEffects;
    }
    eqCapabilities = snapshot.eqCapabilities;
    nativeBoostGain = snapshot.boostGain;
    if (!hasPendingAudioEffectsSync && snapshot.hasChannelSwapPayload) {
      channelSwapEnabled = snapshot.channelSwapEnabled;
    }
    if (snapshot.uri != null && loadedPath == null && hasLoadedSource) {
      loadedPath = currentTrackPath;
    }
    if (!hasLoadedSource) {
      loadedPath = null;
    }
    return true;
  }

  bool beginTransportCommand({
    required int commandId,
    required bool playing,
    Duration threshold = loadingIndicatorThreshold,
  }) {
    if (isDisposed || commandId < _transportCommandId) return false;
    final wasPlaybackLoading = isPlaybackLoading;
    final changed =
        _transportCommandId != commandId ||
        _pendingPlayingIntent != playing ||
        _isPlaybackStarting != playing ||
        _playbackError != null;
    _transportCommandId = commandId;
    _playbackCommandGeneration = commandId;
    _pendingPlayingIntent = playing;
    _isPlaybackStarting = playing;
    _playbackError = null;
    if (playing) {
      beginLoadingIndicatorThreshold(threshold: threshold);
    } else {
      _loadingIndicatorTimer?.cancel();
      _loadingIndicatorTimer = null;
      _suppressTransientLoading = false;
    }
    return changed || wasPlaybackLoading != isPlaybackLoading;
  }

  bool failTransportCommand(int commandId, {String? error}) {
    if (isDisposed || commandId != _transportCommandId) return false;
    if (error != null) _playbackError = error;
    final changed =
        _pendingPlayingIntent != null ||
        _isPlaybackStarting ||
        _suppressTransientLoading;
    _pendingPlayingIntent = null;
    _isPlaybackStarting = false;
    _loadingIndicatorTimer?.cancel();
    _loadingIndicatorTimer = null;
    _suppressTransientLoading = false;
    return changed;
  }

  void applyNativeProgress(NativePlaybackProgressUpdate progress) {
    if (isDisposed) return;
    if (progress.sessionId != id) return;
    _applyProgress(
      progress.position,
      progress.duration,
      progress.bufferedPosition,
    );
  }

  void _applyProgress(
    Duration position,
    Duration? nextDuration,
    Duration buffered, {
    bool clearDuration = false,
  }) {
    final positionChanged = lastKnownPosition != position;
    final durationChanged =
        (nextDuration != null || clearDuration) && duration != nextDuration;
    if (!positionChanged && !durationChanged && bufferedPosition == buffered) {
      return;
    }
    lastKnownPosition = position;
    if (durationChanged) duration = nextDuration;
    bufferedPosition = buffered;
    if (positionChanged && _positionController.hasListener) {
      _positionController.add(position);
    }
    if (durationChanged && _durationController.hasListener) {
      _durationController.add(duration);
    }
    _publishProgress();
  }

  void _publishProgress({bool isDiscontinuous = false}) {
    if (!_progressController.hasListener) return;
    _progressController.add(
      PlaybackPositionSample(
        position: lastKnownPosition,
        duration: duration,
        bufferedPosition: bufferedPosition,
        isDiscontinuous: isDiscontinuous,
      ),
    );
  }

  void setOptimisticState({bool? playing, ProcessingState? processingState}) {
    if (isDisposed) return;
    final nextState = PlayerState(
      playing ?? state.playing,
      processingState ?? state.processingState,
    );
    if (state == nextState) return;
    final previousState = state;
    state = nextState;
    _stateTransitionController.add((
      state: nextState,
      previousState: previousState,
    ));
  }

  void setOptimisticPosition(Duration position) {
    if (isDisposed) return;
    lastKnownPosition = position;
    if (_positionController.hasListener) {
      _positionController.add(position);
    }
    _publishProgress(isDiscontinuous: true);
  }

  void beginLoadingIndicatorThreshold({
    Duration threshold = loadingIndicatorThreshold,
  }) {
    if (isDisposed) return;
    _loadingIndicatorTimer?.cancel();
    if (threshold <= Duration.zero) {
      _loadingIndicatorTimer = null;
      _suppressTransientLoading = false;
      return;
    }
    _suppressTransientLoading = true;
    _loadingIndicatorTimer = Timer(threshold, () {
      _loadingIndicatorTimer = null;
      if (isDisposed) return;
      _suppressTransientLoading = false;
      if (isPlaybackLoading) {
        _stateTransitionController.add((state: state, previousState: state));
      }
    });
  }

  void setOptimisticDuration(Duration? nextDuration) {
    if (isDisposed) return;
    if (duration == nextDuration) return;
    duration = nextDuration;
    if (_durationController.hasListener) {
      _durationController.add(duration);
    }
    _publishProgress();
  }

  void resetStreamsForNewTrack({Duration position = Duration.zero}) {
    if (isDisposed) return;
    _playbackError = null;
    lastKnownPosition = position;
    if (_positionController.hasListener) {
      _positionController.add(position);
    }
    duration = null;
    if (_durationController.hasListener) {
      _durationController.add(null);
    }
    bufferedPosition = Duration.zero;
    _publishProgress();
  }

  Future<void> shutdown() => _shutdownFuture ??= _shutdown();

  Future<void> _shutdown() async {
    invalidatePreparation();
    isDisposed = true;
    _loadingIndicatorTimer?.cancel();
    _loadingIndicatorTimer = null;
    final subscriptionsToCancel = subscriptions.toList(growable: false);
    subscriptions.clear();
    Object? firstError;
    StackTrace? firstStackTrace;
    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action();
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }

    await Future.wait(
      subscriptionsToCancel.map((subscription) => attempt(subscription.cancel)),
    );
    await Future.wait(<Future<void>>[
      attempt(_stateTransitionController.close),
      attempt(_positionController.close),
      attempt(_durationController.close),
      attempt(_progressController.close),
    ]);
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }
}

ProcessingState _nativeProcessingState(String state) {
  switch (state) {
    case 'buffering':
      return ProcessingState.buffering;
    case 'ready':
      return ProcessingState.ready;
    case 'completed':
      return ProcessingState.completed;
    case 'idle':
      return ProcessingState.idle;
    case 'loading':
      return ProcessingState.loading;
    default:
      return ProcessingState.idle;
  }
}

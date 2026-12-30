import 'package:flutter/foundation.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/errors/native_result.dart';
import '../domain/audio_effects.dart';
import '../domain/playback_usage.dart';
import 'native_playback_bridge.dart';
import 'windows_playback_bridge.dart';

class NativePlaybackRepository {
  NativePlaybackRepository({NativePlaybackBridgeBase? bridge})
    : _bridge =
          bridge ??
          (defaultTargetPlatform == TargetPlatform.windows
              ? WindowsPlaybackBridge.instance
              : NativePlaybackBridge.instance);

  final NativePlaybackBridgeBase _bridge;
  final Set<String> _backgroundProgressSources = <String>{};

  bool get handlesQueueCompletion => _bridge.handlesQueueCompletion;

  Future<List<PlaybackUsageBatch>> readUsage() async {
    final source = _bridge;
    return source is PlaybackUsageSource
        ? (source as PlaybackUsageSource).readUsage()
        : const [];
  }

  Future<void> acknowledgeUsage(List<String> batchIds) async {
    final source = _bridge;
    if (source is PlaybackUsageSource) {
      await (source as PlaybackUsageSource).acknowledgeUsage(batchIds);
    }
  }

  Future<void> resetUsage() async {
    final source = _bridge;
    if (source is PlaybackUsageSource) {
      await (source as PlaybackUsageSource).resetUsage();
    }
  }

  Stream<NativePlaybackSnapshot> get snapshots => _bridge.snapshots;

  Stream<PlaybackSubtitleTarget?> get subtitleTargets {
    final source = _bridge;
    return source is NativePlaybackBridge ? source.subtitleTargets : const Stream.empty();
  }

  Stream<PlaybackSubtitleTarget?> get widgetCoverTargets {
    final source = _bridge;
    return source is NativePlaybackBridge
        ? source.widgetCoverTargets.distinct()
        : const Stream.empty();
  }

  Future<void> updatePlaybackSubtitle(PlaybackSubtitleTarget target, String? text) async {
    final source = _bridge;
    if (source is NativePlaybackBridge) await source.updatePlaybackSubtitle(target, text);
  }

  Stream<NativePlaybackProgressUpdate> get progressUpdates =>
      _bridge.progressUpdates;

  void startListening() => _bridge.startListening();

  Future<void> stopListening() => _bridge.stopListening();

  Future<void> dispose() => _bridge.dispose();

  Future<NativeResult<NativePlaybackSnapshot>> prepareSession({
    required String sessionId,
    required Uri uri,
    required String title,
    String? path,
    String? subtitle,
    Uri? artUri,
    Duration startPosition = Duration.zero,
    double volume = 1.0,
    bool repeatOne = false,
    bool autoPlay = false,
    double speed = 1.0,
    NativeAudioEffects? audioEffects,
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
    List<Uri>? candidateUris,
    bool deferPlayerCreation = false,
    bool isTemporary = false,
    bool reuseExistingQueue = false,
  }) {
    return _bridge.prepareSession(
      sessionId: sessionId,
      uri: uri,
      title: title,
      path: path,
      subtitle: subtitle,
      artUri: artUri,
      startPosition: startPosition,
      volume: volume,
      repeatOne: repeatOne,
      autoPlay: autoPlay,
      speed: speed,
      audioEffects: audioEffects,
      queue: queue,
      queueStartIndex: queueStartIndex,
      repeatAll: repeatAll,
      shuffle: shuffle,
      candidateUris: candidateUris,
      deferPlayerCreation: deferPlayerCreation,
      isTemporary: isTemporary,
      reuseExistingQueue: reuseExistingQueue,
    );
  }

  Future<bool?> hasCompletedAutoResume(int generation, int deadlineMs) {
    final source = _bridge;
    return source is NativePlaybackBridge
        ? source.hasCompletedAutoResume(generation, deadlineMs)
        : Future.value(false);
  }

  bool get supportsInitialPlayFade => _bridge is NativePlaybackBridge;

  Future<NativeResult<NativePlaybackSnapshot>> playWithInitialFade(
    String sessionId, {
    required int transportCommandId,
    required double initialFadeMultiplier,
  }) => (_bridge as NativePlaybackBridge).play(
    sessionId,
    transportCommandId: transportCommandId,
    initialFadeMultiplier: initialFadeMultiplier,
  );

  Future<NativeResult<NativePlaybackSnapshot>> play(
    String sessionId, {
    int transportCommandId = 0,
    bool exclusive = false,
  }) {
    return _bridge.play(
      sessionId,
      transportCommandId: transportCommandId,
      exclusive: exclusive,
    );
  }

  Future<NativeResult<NativePlaybackSnapshot>> pause(
    String sessionId, {
    int transportCommandId = 0,
  }) {
    return _bridge.pause(sessionId, transportCommandId: transportCommandId);
  }

  Future<NativeResult<NativePlaybackSnapshot>> stop(String sessionId) {
    return _bridge.stop(sessionId);
  }

  Future<NativeResult<NativePlaybackSnapshot>> seek(
    String sessionId,
    Duration position,
  ) {
    return _bridge.seek(sessionId, position);
  }

  Future<NativeResult<NativePlaybackSnapshot>> setVolume(
    String sessionId,
    double volume,
  ) {
    return _bridge.setVolume(sessionId, volume);
  }

  Future<NativeResult<NativePlaybackSnapshot>> setSpeed(
    String sessionId,
    double speed,
  ) {
    return _bridge.setSpeed(sessionId, speed);
  }

  Future<NativeResult<NativePlaybackSnapshot>> setTemporarySpeed(
    String sessionId,
    double? speed,
  ) {
    return _bridge.setTemporarySpeed(sessionId, speed);
  }

  Future<NativeResult<NativePlaybackSnapshot>> setRepeatOne(
    String sessionId,
    bool repeatOne, {
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
  }) {
    return _bridge.setRepeatOne(
      sessionId,
      repeatOne,
      queue: queue,
      queueStartIndex: queueStartIndex,
      repeatAll: repeatAll,
      shuffle: shuffle,
    );
  }

  Future<NativeResult<NativePlaybackSnapshot>> setAudioEffects(
    String sessionId,
    NativeAudioEffects effects,
  ) {
    return _bridge.setAudioEffects(sessionId, effects);
  }

  Future<NativeResult<bool>> setAbLoop(
    String sessionId, {
    Duration? start,
    Duration? end,
  }) {
    return _bridge.setAbLoop(sessionId, start: start, end: end);
  }

  Future<NativeResult<NativePlaybackSnapshot>> updateQueue(
    String sessionId, {
    required List<Map<String, Object?>> queue,
    int? queueStartIndex,
    int queueRevision = 0,
    bool repeatOne = false,
    bool repeatAll = false,
    bool shuffle = false,
  }) => _bridge.updateQueue(
    sessionId,
    queue: queue,
    queueStartIndex: queueStartIndex,
    queueRevision: queueRevision,
    repeatOne: repeatOne,
    repeatAll: repeatAll,
    shuffle: shuffle,
  );

  Future<NativeResult<void>> updateArtwork(
    String sessionId, {
    required String path,
    Uri? artUri,
  }) => _bridge.updateArtwork(sessionId, path: path, artUri: artUri);

  Future<NativeResult<NativePlaybackSnapshot>> setFadeMultiplier(
    String sessionId,
    double multiplier,
  ) {
    return _bridge.setFadeMultiplier(sessionId, multiplier);
  }

  Future<NativeResult<void>> removeSession(String sessionId) {
    return _bridge.removeSession(sessionId);
  }

  Future<NativeResult<NativePlaybackSnapshot>> setStopAfterCurrentTrack(
    String sessionId,
    bool enabled,
  ) => _bridge.setStopAfterCurrentTrack(sessionId, enabled);

  Future<NativeResult<void>> pauseAll() => _bridge.pauseAll();

  Future<bool> handleDeviceDisconnected({bool routeChanged = false}) =>
      _bridge.handleDeviceDisconnected(routeChanged: routeChanged);

  VideoController? videoControllerForSession(String sessionId) =>
      _bridge.videoControllerForSession(sessionId);

  ({int width, int height})? videoSizeForSession(String sessionId) =>
      _bridge.videoSizeForSession(sessionId);

  void attachVideoSurface(String sessionId) =>
      _bridge.attachVideoSurface(sessionId);

  void detachVideoSurface(String sessionId) =>
      _bridge.detachVideoSurface(sessionId);

  void setBackgroundMode(bool background) =>
      _bridge.setBackgroundMode(background);

  void setBackgroundProgressRequired(bool required) =>
      setBackgroundProgressRequiredFor('subtitle_overlay', required);

  void setBackgroundProgressRequiredFor(String source, bool required) {
    final changed = required
        ? _backgroundProgressSources.add(source)
        : _backgroundProgressSources.remove(source);
    if (!changed) return;
    _bridge.setBackgroundProgressRequired(
      _backgroundProgressSources.isNotEmpty,
    );
  }

  Duration? currentAuthoritativePosition(
    String sessionId, {
    String? expectedPath,
  }) => _bridge.currentAuthoritativePosition(
    sessionId,
    expectedPath: expectedPath,
  );

  Future<NativeResult<void>> clearAll() => _bridge.clearAll();

  Future<NativeResult<void>> setPlaybackBehavior({
    required bool headphonesOnly,
    required bool privatePlayback,
    required bool pauseOnAudioDeviceDisconnect,
    required bool requestAudioFocus,
    required bool pauseOnTransientAudioFocusLoss,
    required bool resumeAfterTransientAudioFocusGain,
    bool softTransitionFade = false,
    bool resumeOnHeadphoneReconnect = false,
    String? audioOutputDeviceId,
  }) {
    return _bridge.setPlaybackBehavior(
      headphonesOnly: headphonesOnly,
      privatePlayback: privatePlayback,
      pauseOnAudioDeviceDisconnect: pauseOnAudioDeviceDisconnect,
      requestAudioFocus: requestAudioFocus,
      pauseOnTransientAudioFocusLoss: pauseOnTransientAudioFocusLoss,
      resumeAfterTransientAudioFocusGain: resumeAfterTransientAudioFocusGain,
      softTransitionFade: softTransitionFade,
      resumeOnHeadphoneReconnect: resumeOnHeadphoneReconnect,
      audioOutputDeviceId: audioOutputDeviceId,
    );
  }

  Future<NativeResult<NativePlaybackBundleSnapshot>> snapshot() {
    return _bridge.snapshot();
  }
}

// ignore_for_file: use_null_aware_elements

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/errors/native_result.dart';
import '../../../core/immutable_collections.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/platform/platform_channels.dart';
import '../domain/audio_effects.dart';
import '../domain/playback_usage.dart';

typedef PlaybackSubtitleTarget = ({String sessionId, String path});

class NativePlaybackSnapshot {
  NativePlaybackSnapshot({
    required this.sessionId,
    required this.playing,
    required this.playWhenReady,
    required this.processingState,
    required this.position,
    required this.bufferedPosition,
    required this.volume,
    this.speed = 1.0,
    required this.boostGain,
    required this.channelSwapEnabled,
    this.hasChannelSwapPayload = true,
    AudioEffectsState? audioEffects,
    this.hasAudioEffectsPayload = true,
    EqCapabilities? eqCapabilities,
    this.uri,
    this.path,
    this.title,
    this.subtitle,
    this.artUri,
    this.duration,
    this.error,
    this.queueIndex = 0,
    this.discardedQueuePrefix = false,
    List<String> retainedUris = const <String>[],
    this.hasRetainedUrisPayload = false,
    this.transportCommandId,
    this.stopAfterCurrentTrack = false,
    this.videoWidth,
    this.videoHeight,
    this.resumePauseBatch = const [],
    this.audioDeviceDisconnectedSessionIds = const [],
  }) : retainedUris = immutableList(retainedUris),
       audioEffects = audioEffects ?? AudioEffectsState.flat,
       eqCapabilities = eqCapabilities ?? EqCapabilities.unsupported;

  final String sessionId;
  final String? uri;
  final String? path;
  final String? title;
  final String? subtitle;
  final String? artUri;
  final bool playing;
  final bool playWhenReady;
  final String processingState;
  final Duration position;
  final Duration bufferedPosition;
  final Duration? duration;
  final double volume;
  final double speed;
  final double boostGain;
  final bool channelSwapEnabled;
  final bool hasChannelSwapPayload;
  final AudioEffectsState audioEffects;
  final bool hasAudioEffectsPayload;
  final EqCapabilities eqCapabilities;
  final String? error;
  final int queueIndex;
  final bool discardedQueuePrefix;
  final List<String> retainedUris;
  final bool hasRetainedUrisPayload;
  final int? transportCommandId;
  final bool stopAfterCurrentTrack;
  final int? videoWidth;
  final int? videoHeight;
  final List<NativePlaybackSnapshot> resumePauseBatch;
  final List<String> audioDeviceDisconnectedSessionIds;

  String? get resolvedPath {
    if (path != null) return path;
    final value = uri;
    if (value == null || value.isEmpty) return null;
    final parsed = Uri.tryParse(value);
    if (parsed == null) return value;
    return switch (parsed.scheme) {
      'file' => parsed.toFilePath(),
      'content' || 'http' || 'https' => value,
      _ => null,
    };
  }

  NativePlaybackSnapshot copyWith({
    String? sessionId,
    String? uri,
    bool clearUri = false,
    String? path,
    bool clearPath = false,
    String? title,
    bool clearTitle = false,
    String? subtitle,
    bool clearSubtitle = false,
    String? artUri,
    bool clearArtUri = false,
    bool? playing,
    bool? playWhenReady,
    String? processingState,
    Duration? position,
    Duration? bufferedPosition,
    Duration? duration,
    bool clearDuration = false,
    double? volume,
    double? speed,
    double? boostGain,
    bool? channelSwapEnabled,
    bool? hasChannelSwapPayload,
    AudioEffectsState? audioEffects,
    bool? hasAudioEffectsPayload,
    EqCapabilities? eqCapabilities,
    String? error,
    bool clearError = false,
    int? queueIndex,
    List<String>? retainedUris,
    bool? hasRetainedUrisPayload,
    int? transportCommandId,
    bool clearTransportCommandId = false,
    bool? stopAfterCurrentTrack,
    int? videoWidth,
    int? videoHeight,
    List<NativePlaybackSnapshot>? resumePauseBatch,
    List<String>? audioDeviceDisconnectedSessionIds,
  }) {
    return NativePlaybackSnapshot(
      sessionId: sessionId ?? this.sessionId,
      uri: clearUri ? null : (uri ?? this.uri),
      path: clearPath ? null : (path ?? this.path),
      title: clearTitle ? null : (title ?? this.title),
      subtitle: clearSubtitle ? null : (subtitle ?? this.subtitle),
      artUri: clearArtUri ? null : (artUri ?? this.artUri),
      playing: playing ?? this.playing,
      playWhenReady: playWhenReady ?? this.playWhenReady,
      processingState: processingState ?? this.processingState,
      position: position ?? this.position,
      bufferedPosition: bufferedPosition ?? this.bufferedPosition,
      duration: clearDuration ? null : (duration ?? this.duration),
      volume: volume ?? this.volume,
      speed: speed ?? this.speed,
      boostGain: boostGain ?? this.boostGain,
      channelSwapEnabled: channelSwapEnabled ?? this.channelSwapEnabled,
      hasChannelSwapPayload:
          hasChannelSwapPayload ??
          (channelSwapEnabled != null ? true : this.hasChannelSwapPayload),
      audioEffects: audioEffects ?? this.audioEffects,
      hasAudioEffectsPayload:
          hasAudioEffectsPayload ??
          (audioEffects != null ? true : this.hasAudioEffectsPayload),
      eqCapabilities: eqCapabilities ?? this.eqCapabilities,
      error: clearError ? null : (error ?? this.error),
      queueIndex: queueIndex ?? this.queueIndex,
      discardedQueuePrefix: discardedQueuePrefix,
      retainedUris: retainedUris ?? this.retainedUris,
      hasRetainedUrisPayload:
          hasRetainedUrisPayload ?? this.hasRetainedUrisPayload,
      transportCommandId: clearTransportCommandId
          ? null
          : (transportCommandId ?? this.transportCommandId),
      resumePauseBatch: resumePauseBatch ?? this.resumePauseBatch,
      audioDeviceDisconnectedSessionIds:
          audioDeviceDisconnectedSessionIds ??
          this.audioDeviceDisconnectedSessionIds,
      stopAfterCurrentTrack:
          stopAfterCurrentTrack ?? this.stopAfterCurrentTrack,
      videoWidth: videoWidth ?? this.videoWidth,
      videoHeight: videoHeight ?? this.videoHeight,
    );
  }

  factory NativePlaybackSnapshot.fromMap(Map<dynamic, dynamic> map) {
    final sessionId = map['sessionId'] as String?;
    if (sessionId == null || sessionId.trim().isEmpty) {
      throw const FormatException(
        'Native playback snapshot is missing sessionId.',
      );
    }
    final hasChannelSwapPayload = map.containsKey('channelSwap');
    final hasAudioEffectsPayload = map.containsKey('audioEffects');
    return NativePlaybackSnapshot(
      sessionId: sessionId,
      uri: map['uri'] as String?,
      path: map['path'] as String?,
      title: map['title'] as String?,
      subtitle: map['subtitle'] as String?,
      artUri: map['artUri'] as String?,
      playing: map['playing'] as bool? ?? false,
      playWhenReady: map['playWhenReady'] as bool? ?? false,
      processingState: map['processingState'] as String? ?? 'idle',
      position: Duration(
        milliseconds: (map['positionMs'] as num?)?.round() ?? 0,
      ),
      bufferedPosition: Duration(
        milliseconds: (map['bufferedPositionMs'] as num?)?.round() ?? 0,
      ),
      duration: map['durationMs'] == null
          ? null
          : Duration(milliseconds: (map['durationMs'] as num).round()),
      volume: (map['volume'] as num?)?.toDouble() ?? 1.0,
      speed: (map['speed'] as num?)?.toDouble() ?? 1.0,
      boostGain: (map['boostGain'] as num?)?.toDouble() ?? 1.0,
      channelSwapEnabled: map['channelSwap'] as bool? ?? false,
      hasChannelSwapPayload: hasChannelSwapPayload,
      audioEffects: AudioEffectsState.fromPlatformMap(map['audioEffects']),
      hasAudioEffectsPayload: hasAudioEffectsPayload,
      eqCapabilities: EqCapabilities.fromJson(map['eqCapabilities']),
      error: map['error'] as String?,
      queueIndex: (map['queueIndex'] as num?)?.toInt() ?? 0,
      discardedQueuePrefix: map['discardedQueuePrefix'] as bool? ?? false,
      retainedUris:
          (map['retainedUris'] as List?)
              ?.whereType<String>()
              .where((value) => value.trim().isNotEmpty)
              .toList(growable: false) ??
          const <String>[],
      hasRetainedUrisPayload: map.containsKey('retainedUris'),
      transportCommandId: (map['transportCommandId'] as num?)?.toInt(),
      stopAfterCurrentTrack: map['stopAfterCurrentTrack'] as bool? ?? false,
      videoWidth: (map['videoWidth'] as num?)?.toInt(),
      videoHeight: (map['videoHeight'] as num?)?.toInt(),
    );
  }
}

class NativePlaybackProgressUpdate {
  const NativePlaybackProgressUpdate({
    required this.sessionId,
    required this.position,
    required this.bufferedPosition,
    required this.nativeElapsedRealtimeMs,
    this.duration,
  });

  final String sessionId;
  final Duration position;
  final Duration bufferedPosition;
  final Duration? duration;
  final int nativeElapsedRealtimeMs;

  factory NativePlaybackProgressUpdate.fromMap(Map<dynamic, dynamic> map) {
    final sessionId = (map['sessionId'] as String?)?.trim();
    if (sessionId == null || sessionId.isEmpty) {
      throw const FormatException(
        'Native playback progress is missing sessionId.',
      );
    }
    return NativePlaybackProgressUpdate(
      sessionId: sessionId,
      position: Duration(
        milliseconds: (map['positionMs'] as num?)?.round() ?? 0,
      ),
      bufferedPosition: Duration(
        milliseconds: (map['bufferedPositionMs'] as num?)?.round() ?? 0,
      ),
      duration: map['durationMs'] == null
          ? null
          : Duration(milliseconds: (map['durationMs'] as num).round()),
      nativeElapsedRealtimeMs:
          (map['nativeElapsedRealtimeMs'] as num?)?.round() ?? 0,
    );
  }
}

List<NativePlaybackProgressUpdate> parseNativePlaybackProgressEvent(
  Map<dynamic, dynamic> event,
) {
  if (event['eventType'] != 'progress') return const [];
  final updates = event['updates'];
  if (updates is! List) return const [];
  return updates
      .whereType<Map<dynamic, dynamic>>()
      .map(NativePlaybackProgressUpdate.fromMap)
      .toList(growable: false);
}

class NativePlaybackBundleSnapshot {
  NativePlaybackBundleSnapshot({
    required List<NativePlaybackSnapshot> sessions,
    this.focusedSessionId,
  }) : sessions = immutableList(sessions);

  final List<NativePlaybackSnapshot> sessions;
  final String? focusedSessionId;

  factory NativePlaybackBundleSnapshot.fromMap(Map<dynamic, dynamic> map) {
    final rawSessions = map['sessions'];
    if (rawSessions is! List) {
      throw const FormatException(
        'Malformed playback snapshot bundle: missing sessions list.',
      );
    }
    final sessions = <NativePlaybackSnapshot>[];
    for (final entry in rawSessions) {
      if (entry is! Map<dynamic, dynamic>) {
        throw const FormatException(
          'Malformed playback snapshot bundle: invalid session entry.',
        );
      }
      sessions.add(NativePlaybackSnapshot.fromMap(entry));
    }
    final focusedSessionId = map['focusedSessionId'];
    if (focusedSessionId != null && focusedSessionId is! String) {
      throw const FormatException(
        'Malformed playback snapshot bundle: invalid focusedSessionId.',
      );
    }
    return NativePlaybackBundleSnapshot(
      sessions: sessions,
      focusedSessionId: focusedSessionId as String?,
    );
  }
}

const String headphonesRequired = 'headphones_required';
const String nativePlaybackQueueResyncRequiredCode = 'queue_resync_required';
const String audioDeviceDisconnectedCode = 'audio_device_disconnected';

abstract interface class NativePlaybackBridgeBase {
  Stream<NativePlaybackSnapshot> get snapshots;

  Stream<NativePlaybackProgressUpdate> get progressUpdates;

  void startListening();

  Future<void> stopListening();

  Future<void> dispose();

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
  });

  Future<NativeResult<NativePlaybackSnapshot>> play(
    String sessionId, {
    int transportCommandId = 0,
    bool exclusive = false,
  });

  Future<NativeResult<NativePlaybackSnapshot>> pause(
    String sessionId, {
    int transportCommandId = 0,
  });

  Future<NativeResult<NativePlaybackSnapshot>> stop(String sessionId);

  Future<NativeResult<NativePlaybackSnapshot>> seek(
    String sessionId,
    Duration position,
  );

  Future<NativeResult<NativePlaybackSnapshot>> setVolume(
    String sessionId,
    double volume,
  );

  Future<NativeResult<NativePlaybackSnapshot>> setSpeed(
    String sessionId,
    double speed,
  );

  Future<NativeResult<NativePlaybackSnapshot>> setTemporarySpeed(
    String sessionId,
    double? speed,
  );

  Future<NativeResult<NativePlaybackSnapshot>> setRepeatOne(
    String sessionId,
    bool repeatOne, {
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
  });

  Future<NativeResult<NativePlaybackSnapshot>> setAudioEffects(
    String sessionId,
    NativeAudioEffects effects,
  );

  /// Sets or clears a native-precision A-B loop range for [sessionId].
  /// Returns `true` when the platform player enforces the loop natively.
  Future<NativeResult<bool>> setAbLoop(
    String sessionId, {
    Duration? start,
    Duration? end,
  }) async => const NativeSuccess<bool>(false);

  Future<NativeResult<NativePlaybackSnapshot>> updateQueue(
    String sessionId, {
    required List<Map<String, Object?>> queue,
    int? queueStartIndex,
    int queueRevision = 0,
    bool repeatOne = false,
    bool repeatAll = false,
    bool shuffle = false,
  });

  Future<NativeResult<void>> updateArtwork(
    String sessionId, {
    required String path,
    Uri? artUri,
  });

  Future<NativeResult<NativePlaybackSnapshot>> setFadeMultiplier(
    String sessionId,
    double multiplier,
  );

  Future<NativeResult<void>> removeSession(String sessionId);

  Future<NativeResult<NativePlaybackSnapshot>> setStopAfterCurrentTrack(
    String sessionId,
    bool enabled,
  );

  Future<NativeResult<void>> pauseAll();

  Future<NativeResult<void>> clearAll();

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
  });

  bool get handlesQueueCompletion;

  Future<bool> handleDeviceDisconnected({bool routeChanged = false});

  VideoController? videoControllerForSession(String sessionId);

  ({int width, int height})? videoSizeForSession(String sessionId);

  void attachVideoSurface(String sessionId);

  void detachVideoSurface(String sessionId);

  void setBackgroundMode(bool background);

  void setBackgroundProgressRequired(bool required);

  Duration? currentAuthoritativePosition(
    String sessionId, {
    String? expectedPath,
  });

  Future<NativeResult<NativePlaybackBundleSnapshot>> snapshot();
}

class NativePlaybackBridge
    implements NativePlaybackBridgeBase, PlaybackUsageSource {
  NativePlaybackBridge._();

  static final NativePlaybackBridge instance = NativePlaybackBridge._();

  @override
  bool get handlesQueueCompletion => true;

  @override
  Future<bool> handleDeviceDisconnected({bool routeChanged = false}) async => false;

  @override
  VideoController? videoControllerForSession(String sessionId) => null;

  @override
  ({int width, int height})? videoSizeForSession(String sessionId) =>
      _videoSizes[sessionId];

  final Map<String, ({int width, int height})> _videoSizes =
      <String, ({int width, int height})>{};

  NativePlaybackSnapshot _recordSnapshot(NativePlaybackSnapshot snapshot) {
    final width = snapshot.videoWidth;
    final height = snapshot.videoHeight;
    if (width != null && width > 0 && height != null && height > 0) {
      _videoSizes[snapshot.sessionId] = (width: width, height: height);
    } else if (snapshot.path == null && snapshot.uri == null) {
      _videoSizes.remove(snapshot.sessionId);
    }
    return snapshot;
  }

  @override
  void attachVideoSurface(String sessionId) {}

  @override
  void detachVideoSurface(String sessionId) {}

  @override
  void setBackgroundMode(bool background) {}

  @override
  void setBackgroundProgressRequired(bool required) {}

  @override
  Duration? currentAuthoritativePosition(
    String sessionId, {
    String? expectedPath,
  }) => null;

  static const MethodChannel _methods = MethodChannel(
    NativePlaybackChannel.name,
  );
  static const EventChannel _events = EventChannel(
    NativePlaybackChannel.eventName,
  );

  StreamController<NativePlaybackSnapshot>? _snapshotController;
  StreamController<PlaybackSubtitleTarget?>? _subtitleTargets;
  StreamController<PlaybackSubtitleTarget?>? _widgetCoverTargets;
  Stream<PlaybackSubtitleTarget?> get widgetCoverTargets =>
      (_widgetCoverTargets ??= StreamController<PlaybackSubtitleTarget?>.broadcast()).stream;
  Stream<PlaybackSubtitleTarget?> get subtitleTargets =>
      (_subtitleTargets ??= StreamController<PlaybackSubtitleTarget?>.broadcast()).stream;
  StreamController<NativePlaybackSnapshot> get _controller =>
      _snapshotController ??=
          StreamController<NativePlaybackSnapshot>.broadcast();
  StreamController<NativePlaybackProgressUpdate>? _progressController;
  StreamController<NativePlaybackProgressUpdate>
  get _progressUpdatesController => _progressController ??=
      StreamController<NativePlaybackProgressUpdate>.broadcast();
  StreamSubscription<dynamic>? _eventSubscription;
  Timer? _reconnectTimer;
  bool _listeningEnabled = false;
  int _reconnectAttempt = 0;
  int _subscriptionGeneration = 0;
  Future<void> _attachSerial = Future<void>.value();
  bool _attachQueued = false;

  @override
  Stream<NativePlaybackSnapshot> get snapshots => _controller.stream;

  @override
  Stream<NativePlaybackProgressUpdate> get progressUpdates =>
      _progressUpdatesController.stream;

  @override
  void startListening() {
    _listeningEnabled = true;
    if (_eventSubscription != null || _attachQueued) return;
    _reconnectAttempt = 0;
    unawaited(_queueAttach());
  }

  Future<void> _queueAttach() {
    if (_attachQueued) return _attachSerial;
    _attachQueued = true;
    _attachSerial = _attachSerial
        .then<void>((_) => _attachEventListener())
        .catchError((Object error, StackTrace stackTrace) {
          AppLogService.error(
            'native_playback_event_attach_failed',
            error: error,
            stackTrace: stackTrace,
          );
        })
        .whenComplete(() {
          _attachQueued = false;
        });
    return _attachSerial;
  }

  Future<void> _attachEventListener() async {
    if (!_listeningEnabled) return;
    final generation = ++_subscriptionGeneration;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final previous = _eventSubscription;
    _eventSubscription = null;
    try {
      await previous?.cancel();
    } catch (error, stackTrace) {
      AppLogService.error(
        'native_playback_event_subscription_cancel_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (!_listeningEnabled || generation != _subscriptionGeneration) return;
    late final StreamSubscription<dynamic> subscription;
    subscription = _events.receiveBroadcastStream().listen(
      (event) {
        if (generation != _subscriptionGeneration ||
            !identical(_eventSubscription, subscription)) {
          return;
        }
        _reconnectAttempt = 0;
        if (event is Map) {
          try {
            final eventType = event['eventType'];
            if (eventType == 'subtitleTarget') {
              final id = event['sessionId'] as String?;
              final path = event['path'] as String?;
              final target = id == null || path == null ? null : (sessionId: id, path: path);
              _subtitleTargets?.add(target);
              _widgetCoverTargets?.add(event['hasWidgets'] == true ? target : null);
            } else if (eventType == 'progress') {
              for (final update in parseNativePlaybackProgressEvent(event)) {
                _progressUpdatesController.add(update);
              }
            } else if (eventType == 'resumePauseBatch') {
              final batch = (event['sessions'] as List)
                  .map(
                    (value) =>
                        _recordSnapshot(NativePlaybackSnapshot.fromMap(value as Map)),
                  )
                  .toList(growable: false);
              if (batch.isNotEmpty) {
                _controller.add(batch.last.copyWith(resumePauseBatch: batch));
              }
            } else if (eventType == 'audioDeviceDisconnected') {
              final rawIds = event['sessionIds'];
              if (rawIds is List) {
                final ids = rawIds
                    .whereType<String>()
                    .where((id) => id.isNotEmpty)
                    .toList(growable: false);
                if (ids.isNotEmpty) {
                  _controller.add(
                    NativePlaybackSnapshot(
                      sessionId: ids.first,
                      playing: false,
                      playWhenReady: false,
                      processingState: 'idle',
                      position: Duration.zero,
                      bufferedPosition: Duration.zero,
                      volume: 1.0,
                      boostGain: 1.0,
                      channelSwapEnabled: false,
                      audioDeviceDisconnectedSessionIds: ids,
                    ),
                  );
                }
              }
            } else if (eventType == null) {
              _controller.add(_recordSnapshot(NativePlaybackSnapshot.fromMap(event)));
            } else {
              AppLogService.warning(
                'native_playback_unknown_event type=$eventType',
              );
            }
          } catch (error, stackTrace) {
            AppLogService.error(
              'native_playback_invalid_event',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
      },
      onError: (Object error) {
        AppLogService.error(
          'native_playback_event_channel_failed',
          error: error,
        );
        unawaited(_handleEventDisconnect(generation, subscription));
      },
      onDone: () {
        unawaited(_handleEventDisconnect(generation, subscription));
      },
      cancelOnError: false,
    );
    _eventSubscription = subscription;
  }

  Future<void> _handleEventDisconnect(
    int generation,
    StreamSubscription<dynamic> subscription,
  ) async {
    if (generation != _subscriptionGeneration ||
        !identical(_eventSubscription, subscription)) {
      return;
    }
    _eventSubscription = null;
    final reconnectGeneration = ++_subscriptionGeneration;
    try {
      await subscription.cancel();
    } catch (error, stackTrace) {
      AppLogService.warning(
        'native_playback_event_disconnect_cancel_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (reconnectGeneration != _subscriptionGeneration) return;
    _scheduleReconnect(reconnectGeneration);
  }

  void _scheduleReconnect(int generation) {
    if (!_listeningEnabled) return;
    final delay = Duration(
      milliseconds: nativePlaybackReconnectDelayMs(_reconnectAttempt),
    );
    if (_reconnectAttempt < 5) _reconnectAttempt++;
    AppLogService.warning(
      'native_playback_reconnecting delayMs=${delay.inMilliseconds} '
      'attempt=$_reconnectAttempt',
    );
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      if (!_listeningEnabled ||
          generation != _subscriptionGeneration ||
          _eventSubscription != null) {
        return;
      }
      unawaited(_queueAttach());
    });
  }

  @override
  Future<void> stopListening() async {
    _listeningEnabled = false;
    _subscriptionGeneration++;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _attachSerial;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
  }

  @override
  Future<void> dispose() async {
    await stopListening();
    await _snapshotController?.close();
    _snapshotController = null;
    await _progressController?.close();
    _progressController = null;
    await _subtitleTargets?.close();
    _subtitleTargets = null;
    await _widgetCoverTargets?.close();
    _widgetCoverTargets = null;
  }

  @override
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
    return _invokeSnapshot(NativePlaybackMethod.prepareSession, {
      'sessionId': sessionId,
      'uri': uri.toString(),

      if (path != null) 'path': path,
      'title': title,

      if (subtitle != null) 'subtitle': subtitle,

      if (artUri != null) 'artUri': artUri.toString(),
      'startPositionMs': startPosition.inMilliseconds,
      'volume': volume,
      'speed': speed,
      'audioEffects':
          (audioEffects ??
                  NativeAudioEffects(
                    state: AudioEffectsState.flat,
                    channelSwapEnabled: false,
                  ))
              .toPlatformMap(),
      'repeatOne': repeatOne,
      'autoPlay': autoPlay,

      if (reuseExistingQueue) 'reuseExistingQueue': true,
      if (!reuseExistingQueue && queue != null && queue.isNotEmpty)
        'queue': queue,

      if (queueStartIndex != null) 'queueStartIndex': queueStartIndex,
      'repeatAll': repeatAll,
      'shuffle': shuffle,
      if (candidateUris != null && candidateUris.isNotEmpty)
        'candidateUris': candidateUris
            .map((candidate) => candidate.toString())
            .toList(growable: false),
      'deferPlayerCreation': deferPlayerCreation,
      'isTemporary': isTemporary,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> play(
    String sessionId, {
    int transportCommandId = 0,
    bool exclusive = false,
    double? initialFadeMultiplier,
  }) {
    return _invokeSnapshot(NativePlaybackMethod.play, {
      if (initialFadeMultiplier != null)
        'initialFadeMultiplier': initialFadeMultiplier,
      'sessionId': sessionId,
      'transportCommandId': transportCommandId,
      'exclusive': exclusive,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> pause(
    String sessionId, {
    int transportCommandId = 0,
  }) {
    return _invokeSnapshot(NativePlaybackMethod.pause, {
      'sessionId': sessionId,
      'transportCommandId': transportCommandId,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> stop(String sessionId) {
    return _invokeSnapshot(NativePlaybackMethod.stop, {'sessionId': sessionId});
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> seek(
    String sessionId,
    Duration position,
  ) {
    return _invokeSnapshot(NativePlaybackMethod.seek, {
      'sessionId': sessionId,
      'positionMs': position.inMilliseconds,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setVolume(
    String sessionId,
    double volume,
  ) {
    return _invokeSnapshot(NativePlaybackMethod.setVolume, {
      'sessionId': sessionId,
      'volume': volume,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setSpeed(
    String sessionId,
    double speed,
  ) {
    return _invokeSnapshot(NativePlaybackMethod.setSpeed, {
      'sessionId': sessionId,
      'speed': speed,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setTemporarySpeed(
    String sessionId,
    double? speed,
  ) {
    return _invokeSnapshot(NativePlaybackMethod.setTemporarySpeed, {
      'sessionId': sessionId,
      'speed': speed,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setRepeatOne(
    String sessionId,
    bool repeatOne, {
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
  }) {
    return _invokeSnapshot(NativePlaybackMethod.setRepeatOne, {
      'sessionId': sessionId,
      'repeatOne': repeatOne,

      if (queue != null && queue.isNotEmpty) 'queue': queue,

      if (queueStartIndex != null) 'queueStartIndex': queueStartIndex,
      'repeatAll': repeatAll,
      'shuffle': shuffle,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setAudioEffects(
    String sessionId,
    NativeAudioEffects effects,
  ) {
    return _invokeSnapshot(NativePlaybackMethod.setAudioEffects, {
      'sessionId': sessionId,
      'effects': effects.toPlatformMap(),
    });
  }

  @override
  Future<NativeResult<bool>> setAbLoop(
    String sessionId, {
    Duration? start,
    Duration? end,
  }) {
    return _invokeValue<bool>(NativePlaybackMethod.setAbLoop, (value) {
      if (value is bool) return value;
      if (value is Map && value['supported'] is bool) {
        return value['supported'] as bool;
      }
      return true;
    }, {
      'sessionId': sessionId,
      'startMs': start?.inMilliseconds,
      'endMs': end?.inMilliseconds,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> updateQueue(
    String sessionId, {
    required List<Map<String, Object?>> queue,
    int? queueStartIndex,
    int queueRevision = 0,
    bool repeatOne = false,
    bool repeatAll = false,
    bool shuffle = false,
  }) => _invokeSnapshot(NativePlaybackMethod.updateQueue, {
    'sessionId': sessionId,
    'queue': queue,
    'queueRevision': queueRevision,
    if (queueStartIndex != null) 'queueStartIndex': queueStartIndex,
    'repeatOne': repeatOne,
    'repeatAll': repeatAll,
    'shuffle': shuffle,
  });

  Future<NativeResult<void>> updatePlaybackSubtitle(PlaybackSubtitleTarget target, String? text) =>
      _invokeVoid(NativePlaybackMethod.updatePlaybackSubtitle, {
        'sessionId': target.sessionId,
        'path': target.path,
        'text': text,
      });

  @override
  Future<NativeResult<void>> updateArtwork(
    String sessionId, {
    required String path,
    Uri? artUri,
  }) => _invokeVoid(NativePlaybackMethod.updateArtwork, {
    'sessionId': sessionId,
    'path': path,
    'artUri': artUri?.toString(),
  });

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setFadeMultiplier(
    String sessionId,
    double multiplier,
  ) {
    return _invokeSnapshot(NativePlaybackMethod.setFadeMultiplier, {
      'sessionId': sessionId,
      'multiplier': multiplier,
    });
  }

  @override
  Future<NativeResult<void>> removeSession(String sessionId) {
    _videoSizes.remove(sessionId);
    return _invokeVoid(NativePlaybackMethod.removeSession, {
      'sessionId': sessionId,
    });
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setStopAfterCurrentTrack(
    String sessionId,
    bool enabled,
  ) => _invokeSnapshot(NativePlaybackMethod.setStopAfterCurrentTrack, {
    'sessionId': sessionId,
    'enabled': enabled,
  });

  @override
  Future<NativeResult<void>> pauseAll() {
    return _invokeVoid(NativePlaybackMethod.pauseAll);
  }

  @override
  Future<NativeResult<void>> clearAll() {
    _videoSizes.clear();
    return _invokeVoid(NativePlaybackMethod.clearAll);
  }

  @override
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
    return _invokeVoid(NativePlaybackMethod.setPlaybackBehavior, {
      'headphonesOnly': headphonesOnly,
      'privatePlayback': privatePlayback,
      'pauseOnAudioDeviceDisconnect': pauseOnAudioDeviceDisconnect,
      'requestAudioFocus': requestAudioFocus,
      'pauseOnTransientAudioFocusLoss': pauseOnTransientAudioFocusLoss,
      'resumeAfterTransientAudioFocusGain': resumeAfterTransientAudioFocusGain,
      'softTransitionFade': softTransitionFade,
      'resumeOnHeadphoneReconnect': resumeOnHeadphoneReconnect,
    });
  }

  @override
  Future<NativeResult<NativePlaybackBundleSnapshot>> snapshot() {
    return _invokeValue(
      NativePlaybackMethod.snapshot,
      (value) {
        if (value is! Map) {
          throw const FormatException(
            'Malformed playback snapshot bundle: expected map value.',
          );
        }
        final bundle = NativePlaybackBundleSnapshot.fromMap(value);
        bundle.sessions.forEach(_recordSnapshot);
        return bundle;
      },
    );
  }

  @override
  Future<List<PlaybackUsageBatch>> readUsage() async {
    final raw = await _invokeRaw('readUsage');
    if (raw['ok'] != true) {
      throw StateError(raw['error']?.toString() ?? 'Usage read failed');
    }
    return (raw['value'] as List)
        .map((e) => PlaybackUsageBatch.fromMap(e as Map))
        .toList();
  }

  @override
  Future<void> acknowledgeUsage(List<String> batchIds) async {
    final result = await _invokeVoid('acknowledgeUsage', {
      'batchIds': batchIds,
    });
    if (result.isFailure) throw StateError(result.errorOrNull!);
  }

  @override
  Future<void> resetUsage() async {
    final result = await _invokeVoid('resetUsage');
    if (result.isFailure) throw StateError(result.errorOrNull!);
  }

  Future<bool?> hasCompletedAutoResume(int generation, int deadlineMs) async {
    final result = await _invokeValue<bool>(
      'hasCompletedAutoResume',
      (value) => value as bool,
      {'generation': generation, 'deadlineMs': deadlineMs},
    );
    return result.valueOrNull;
  }

  Future<Map<dynamic, dynamic>> _invokeRaw(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final result = await _methods.invokeMethod<Map<dynamic, dynamic>>(
      method,
      arguments,
    );
    return result ?? const <dynamic, dynamic>{};
  }

  Future<NativeResult<void>> _invokeVoid(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final result = await _invokeValue<Object?>(method, (_) => null, arguments);
    return switch (result) {
      NativeSuccess<Object?>() => const NativeSuccess<void>(),
      NativeFailure<Object?>(
        message: final message,
        code: final code,
        details: final details,
      ) =>
        NativeFailure<void>(message, code: code, details: details),
    };
  }

  Future<NativeResult<NativePlaybackSnapshot>> _invokeSnapshot(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    return _invokeValue<NativePlaybackSnapshot>(method, (value) {
      if (value is Map) {
        return _recordSnapshot(NativePlaybackSnapshot.fromMap(value));
      }
      return null;
    }, arguments);
  }

  Future<NativeResult<T>> _invokeValue<T>(
    String method,
    T? Function(Object? value) decode, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      final raw = await _invokeRaw(method, arguments);
      final ok = raw['ok'] as bool? ?? false;
      if (!ok) {
        final code =
            raw['errorCode'] as String? ?? NativeErrorCode.platformError;
        final message =
            raw['error'] as String? ??
            'Native playback call failed: $method returned no error message.';
        return NativeFailure<T>(message, code: code, details: raw['details']);
      }
      return NativeSuccess<T>(decode(raw['value']));
    } on PlatformException catch (error) {
      return NativeFailure<T>(
        error.message ?? error.code,
        code: error.code,
        details: error.details,
      );
    } catch (error) {
      return NativeFailure<T>(error.toString());
    }
  }
}

int nativePlaybackReconnectDelayMs(int attempt) {
  const delays = <int>[200, 400, 800, 1600, 3200, 5000];
  if (attempt <= 0) return delays.first;
  if (attempt >= delays.length) return delays.last;
  return delays[attempt];
}

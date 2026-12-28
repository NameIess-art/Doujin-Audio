import 'dart:async';
import 'dart:math';

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/time_segment_label.dart';
import '../domain/playback_persistence_repository.dart';
import 'playback_facade.dart';
import 'playback_track_resolver.dart';

final class PlaybackTimeSegmentService {
  PlaybackTimeSegmentService({
    required PlaybackPersistenceRepository database,
    required PlaybackFacade playback,
    required PlaybackTrackResolver paths,
    Future<bool> Function(String trackKey)? exportLabels,
    Stream<void>? syncedLabels,
    DateTime Function()? now,
    Random? random,
  }) : _database = database,
       _playback = playback,
       _paths = paths,
       _exportLabels = exportLabels,
       _now = now ?? DateTime.now,
       _random = random ?? Random() {
    _playbackSubscription = _playback.catalogStates.listen(
      (_) => _pruneSessions(),
    );
    _playback.addManualSeekListener(handleManualSeek);
    _syncSubscription = syncedLabels
        ?.asyncMap((_) => _refreshSyncedLabels())
        .listen(null);
  }

  final PlaybackPersistenceRepository _database;
  final PlaybackFacade _playback;
  final PlaybackTrackResolver _paths;
  final Future<bool> Function(String trackKey)? _exportLabels;
  final DateTime Function() _now;
  final Random _random;
  final Map<String, _TimeSegmentLoopRuntime> _loops =
      <String, _TimeSegmentLoopRuntime>{};
  final Map<String, StreamSubscription<Duration>> _positionSubscriptions =
      <String, StreamSubscription<Duration>>{};
  final Set<String> _pendingSeeks = <String>{};
  late final StreamSubscription<Object?> _playbackSubscription;
  final _labelsChanged = StreamController<void>.broadcast();
  late final StreamSubscription<void>? _syncSubscription;
  bool _disposed = false;

  Stream<void> get labelsChanged => _labelsChanged.stream;

  Future<void> _refreshSyncedLabels() async {
    final active = Map.of(_loops);
    for (final key in active.values.map((loop) => loop.trackKey).toSet()) {
      if (_disposed) return;
      final List<TimeSegmentLabel> labels;
      try {
        labels = await loadLabels(key);
      } catch (error, stack) {
        AppLogService.warning(
          'Time segment loops failed to refresh',
          error: error,
          stackTrace: stack,
        );
        continue;
      }
      if (_disposed) return;
      for (final MapEntry(key: sessionId, value: loop) in active.entries) {
        // A manual seek or a new loop may have replaced this one during I/O.
        if (loop.trackKey != key || !identical(_loops[sessionId], loop)) {
          continue;
        }
        final label = labels
            .where((label) => label.id == loop.labelId)
            .firstOrNull;
        if (label == null) {
          _clearLoop(sessionId);
        } else {
          _loops[sessionId] = _TimeSegmentLoopRuntime.fromLabel(label);
        }
      }
    }
    if (!_disposed) _labelsChanged.add(null);
  }

  ({String trackKey, bool cacheable}) _resolveSessionTrackKey(
    String sessionId,
    String trackPath,
  ) {
    final track = _paths.sessionTrackForPath(sessionId, trackPath);
    if (track != null) {
      return (trackKey: TimeSegmentLabel.trackKeyFor(track), cacheable: true);
    }
    return (
      trackKey: PathMatcher.normalize(trackPath),
      cacheable: !PathMatcher.isRemoteUri(trackPath),
    );
  }

  String trackKeyForTrack(MusicTrack track) =>
      TimeSegmentLabel.trackKeyFor(track);

  Future<List<TimeSegmentLabel>> loadLabels(String trackKey) =>
      _database.loadTimeSegmentLabels(trackKey);

  Future<bool> saveLabel(TimeSegmentLabel label) async {
    await _database.upsertTimeSegmentLabel(label);
    for (final entry in _loops.entries.toList(growable: false)) {
      if (entry.value.labelId == label.id) {
        final session = _playback.sessionById(entry.key);
        final trackPath = session?.currentTrackPath;
        final resolved = trackPath != null && trackPath.isNotEmpty
            ? _resolveSessionTrackKey(entry.key, trackPath)
            : null;
        _loops[entry.key] = _TimeSegmentLoopRuntime.fromLabel(
          label,
          cachedTrackPath: resolved?.cacheable == true ? trackPath : null,
          cachedTrackKey: resolved?.cacheable == true
              ? resolved!.trackKey
              : null,
        );
      }
    }
    return await _exportLabels?.call(label.trackKey) ?? true;
  }

  Future<bool> deleteLabel(TimeSegmentLabel label) async {
    final id = label.id;
    await _database.deleteTimeSegmentLabel(id);
    final affected = _loops.entries
        .where((entry) => entry.value.labelId == id)
        .map((entry) => entry.key)
        .toList(growable: false);
    for (final sessionId in affected) {
      _clearLoop(sessionId);
    }
    return await _exportLabels?.call(label.trackKey) ?? true;
  }

  String? loopLabelIdForSession(String sessionId, {required String? trackKey}) {
    final loop = _loops[sessionId];
    return loop == null || loop.trackKey != trackKey ? null : loop.labelId;
  }

  void toggleLoop({
    required String sessionId,
    required TimeSegmentLabel label,
  }) {
    final session = _playback.sessionById(sessionId);
    if (session == null) return;
    final current = _loops[sessionId];
    if (current?.labelId == label.id && current?.trackKey == label.trackKey) {
      _clearLoop(sessionId);
      return;
    }
    final trackPath = session.currentTrackPath;
    final resolved = trackPath.isNotEmpty
        ? _resolveSessionTrackKey(sessionId, trackPath)
        : null;
    _loops[sessionId] = _TimeSegmentLoopRuntime.fromLabel(
      label,
      cachedTrackPath: resolved?.cacheable == true ? trackPath : null,
      cachedTrackKey: resolved?.cacheable == true ? resolved!.trackKey : null,
    );
    _syncBackgroundProgressRequirement();
    _bindPosition(sessionId);
    if (resolved?.trackKey == label.trackKey &&
        !label.contains(session.position)) {
      _seekToStart(sessionId, label.start);
    }
  }

  void handleManualSeek(String sessionId, Duration position) {
    final loop = _loops[sessionId];
    if (loop == null ||
        !_matchesLoopTrackKey(sessionId, loop) ||
        loop.contains(position)) {
      return;
    }
    _clearLoop(sessionId);
  }

  TimeSegmentLabel buildLabel({
    required String trackKey,
    required String name,
    required Duration start,
    required Duration end,
    required int colorValue,
    TimeSegmentLabel? existing,
  }) {
    final timestamp = _now();
    return TimeSegmentLabel(
      id: existing?.id ?? _newId(timestamp),
      trackKey: trackKey,
      name: name.trim(),
      start: start,
      end: end,
      colorValue: colorValue,
      createdAt: existing?.createdAt ?? timestamp,
      updatedAt: timestamp,
    );
  }

  int nextColor(List<TimeSegmentLabel> labels) {
    final used = labels.map((label) => label.colorValue).toSet();
    for (final color in kTimeSegmentLabelPalette) {
      if (!used.contains(color)) return color;
    }
    return kTimeSegmentLabelPalette[labels.length %
        kTimeSegmentLabelPalette.length];
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _playback.removeManualSeekListener(handleManualSeek);
    await _syncSubscription?.cancel();
    await _labelsChanged.close();
    await _playbackSubscription.cancel();
    await _clearAll();
  }

  void _bindPosition(String sessionId) {
    if (_positionSubscriptions.containsKey(sessionId)) return;
    final session = _playback.sessionById(sessionId);
    if (session == null) return;
    _positionSubscriptions[sessionId] = session.positionStream.listen(
      (position) => _handlePosition(sessionId, position),
    );
  }

  bool _matchesLoopTrackKey(String sessionId, _TimeSegmentLoopRuntime loop) {
    final session = _playback.sessionById(sessionId);
    final trackPath = session?.currentTrackPath;
    if (session == null || trackPath == null || trackPath.isEmpty) return false;
    if (loop.cachedTrackPath == trackPath) {
      return loop.cachedTrackKey == loop.trackKey;
    }
    final resolved = _resolveSessionTrackKey(sessionId, trackPath);
    if (resolved.cacheable) {
      loop.cachedTrackPath = trackPath;
      loop.cachedTrackKey = resolved.trackKey;
    } else {
      loop.cachedTrackPath = null;
      loop.cachedTrackKey = null;
    }
    return resolved.trackKey == loop.trackKey;
  }

  void _handlePosition(String sessionId, Duration position) {
    final loop = _loops[sessionId];
    if (loop == null || !_matchesLoopTrackKey(sessionId, loop)) return;
    const tolerance = Duration(milliseconds: 1500);
    if (position < loop.start - tolerance || position > loop.end + tolerance) {
      _seekToStart(sessionId, loop.start);
      return;
    }
    if (position >= loop.end && !_pendingSeeks.contains(sessionId)) {
      _seekToStart(sessionId, loop.start);
    }
  }

  void _seekToStart(String sessionId, Duration start) {
    if (_disposed || !_pendingSeeks.add(sessionId)) return;
    unawaited(
      _playback
          .seekSession(sessionId, start, isManual: false)
          .whenComplete(() => _pendingSeeks.remove(sessionId)),
    );
  }

  void _syncBackgroundProgressRequirement() {
    _playback.nativeRepository.setBackgroundProgressRequiredFor(
      'time_segment_loop',
      _loops.isNotEmpty,
    );
  }

  void _pruneSessions() {
    final activeIds = _playback.catalogState.sessions
        .map((session) => session.id)
        .toSet();
    for (final sessionId in _positionSubscriptions.keys.toList()) {
      if (!activeIds.contains(sessionId)) _clearLoop(sessionId);
    }
  }

  void _clearLoop(String sessionId) {
    _loops.remove(sessionId);
    _pendingSeeks.remove(sessionId);
    _syncBackgroundProgressRequirement();
    final subscription = _positionSubscriptions.remove(sessionId);
    if (subscription != null) unawaited(subscription.cancel());
  }

  Future<void> _clearAll() async {
    _loops.clear();
    _pendingSeeks.clear();
    _syncBackgroundProgressRequirement();
    final subscriptions = _positionSubscriptions.values.toList(growable: false);
    _positionSubscriptions.clear();
    await Future.wait(
      subscriptions.map((subscription) => subscription.cancel()),
    );
  }

  String _newId(DateTime timestamp) {
    final randomPart = _random.nextInt(0x7fffffff).toRadixString(16);
    return 'segment_${timestamp.microsecondsSinceEpoch}_$randomPart';
  }
}

final class _TimeSegmentLoopRuntime {
  _TimeSegmentLoopRuntime({
    required this.trackKey,
    required this.labelId,
    required this.start,
    required this.end,
    this.cachedTrackPath,
    this.cachedTrackKey,
  });

  factory _TimeSegmentLoopRuntime.fromLabel(
    TimeSegmentLabel label, {
    String? cachedTrackPath,
    String? cachedTrackKey,
  }) => _TimeSegmentLoopRuntime(
    trackKey: label.trackKey,
    labelId: label.id,
    start: label.start,
    end: label.end,
    cachedTrackPath: cachedTrackPath,
    cachedTrackKey: cachedTrackKey,
  );

  final String trackKey;
  final String labelId;
  final Duration start;
  final Duration end;
  String? cachedTrackPath;
  String? cachedTrackKey;

  bool contains(Duration position) => position >= start && position <= end;
}

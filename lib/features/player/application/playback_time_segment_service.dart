import 'dart:async';
import 'dart:math';

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/time_segment_label.dart';
import '../domain/playback_persistence_repository.dart';
import 'playback_facade.dart';
import 'playback_session.dart';
import 'playback_track_resolver.dart';

class TempAbLoopState {
  const TempAbLoopState({
    required this.trackKey,
    this.pointA,
    this.pointB,
  });

  final String trackKey;
  final Duration? pointA;
  final Duration? pointB;

  bool get isActive =>
      pointA != null && pointB != null && pointB! > pointA!;
}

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
  final Map<String, TempAbLoopState> _tempLoops =
      <String, TempAbLoopState>{};
  final _bindings = <String, ({
    PlaybackSession session,
    StreamSubscription<Duration> position,
    StreamSubscription<PlaybackStateTransition> state,
  })>{};
  final Set<String> _pendingSeeks = <String>{};
  late final StreamSubscription<Object?> _playbackSubscription;
  final _labelsChanged = StreamController<void>.broadcast();
  final _loopStateChanged = StreamController<void>.broadcast();
  late final StreamSubscription<void>? _syncSubscription;
  bool _disposed = false;

  static const String _tempLoopLabelId = '__temp_ab_loop__';

  Stream<void> get labelsChanged => _labelsChanged.stream;
  Stream<void> get loopStateChanged => _loopStateChanged.stream;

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
        if (loop.labelId == _tempLoopLabelId) continue;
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
          final updated = _TimeSegmentLoopRuntime.fromLabel(label);
          _loops[sessionId] = updated;
          _syncNativeAbLoop(sessionId, updated);
          _notifyLoopStateChanged();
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
        final updated = _TimeSegmentLoopRuntime.fromLabel(
          label,
          cachedTrackPath: resolved?.cacheable == true ? trackPath : null,
          cachedTrackKey: resolved?.cacheable == true
              ? resolved!.trackKey
              : null,
        );
        _loops[entry.key] = updated;
        _syncNativeAbLoop(entry.key, updated);
        _notifyLoopStateChanged();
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
    if (loop == null ||
        loop.trackKey != trackKey ||
        loop.labelId == _tempLoopLabelId) {
      return null;
    }
    return loop.labelId;
  }

  TempAbLoopState? tempLoopForSession(
    String sessionId, {
    required String? trackKey,
  }) {
    final state = _tempLoops[sessionId];
    if (state == null || state.trackKey != trackKey) return null;
    return state;
  }

  void setTempLoopPointA(String sessionId, {Duration? position}) {
    final session = _playback.sessionById(sessionId);
    if (session == null || session.currentTrackPath.isEmpty) return;
    final resolved = _resolveSessionTrackKey(sessionId, session.currentTrackPath);
    final pos = position ?? session.position;
    final existing = _tempLoops[sessionId];
    final existingB = existing?.trackKey == resolved.trackKey
        ? existing?.pointB
        : null;
    final nextB = existingB != null && existingB > pos ? existingB : null;
    _tempLoops[sessionId] = TempAbLoopState(
      trackKey: resolved.trackKey,
      pointA: pos,
      pointB: nextB,
    );
    if (nextB != null) {
      _activateLoopRuntime(
        sessionId: sessionId,
        runtime: _TimeSegmentLoopRuntime(
          trackKey: resolved.trackKey,
          labelId: _tempLoopLabelId,
          start: pos,
          end: nextB,
          cachedTrackPath: resolved.cacheable ? session.currentTrackPath : null,
          cachedTrackKey: resolved.cacheable ? resolved.trackKey : null,
        ),
        seekIfOutside: true,
      );
    } else {
      if (_loops[sessionId]?.labelId == _tempLoopLabelId) {
        _clearLoop(sessionId, keepTempPoints: true);
      }
      _notifyLoopStateChanged();
    }
  }

  void setTempLoopPointB(String sessionId, {Duration? position}) {
    final session = _playback.sessionById(sessionId);
    if (session == null || session.currentTrackPath.isEmpty) return;
    final resolved = _resolveSessionTrackKey(sessionId, session.currentTrackPath);
    final pos = position ?? session.position;
    final existing = _tempLoops[sessionId];
    final pointA = existing?.trackKey == resolved.trackKey
        ? existing?.pointA
        : null;
    if (pointA == null || pos <= pointA) {
      _tempLoops[sessionId] = TempAbLoopState(
        trackKey: resolved.trackKey,
        pointA: pos,
      );
      if (_loops[sessionId]?.labelId == _tempLoopLabelId) {
        _clearLoop(sessionId, keepTempPoints: true);
      }
      _notifyLoopStateChanged();
      return;
    }
    setTempLoopRange(sessionId, start: pointA, end: pos);
  }

  void setTempLoopRange(
    String sessionId, {
    required Duration start,
    required Duration end,
  }) {
    final session = _playback.sessionById(sessionId);
    if (session == null || session.currentTrackPath.isEmpty || end <= start) {
      return;
    }
    final resolved = _resolveSessionTrackKey(sessionId, session.currentTrackPath);
    _tempLoops[sessionId] = TempAbLoopState(
      trackKey: resolved.trackKey,
      pointA: start,
      pointB: end,
    );
    _activateLoopRuntime(
      sessionId: sessionId,
      runtime: _TimeSegmentLoopRuntime(
        trackKey: resolved.trackKey,
        labelId: _tempLoopLabelId,
        start: start,
        end: end,
        cachedTrackPath: resolved.cacheable ? session.currentTrackPath : null,
        cachedTrackKey: resolved.cacheable ? resolved.trackKey : null,
      ),
      seekIfOutside: true,
    );
  }

  void clearTempLoop(String sessionId) {
    final hadTemp = _tempLoops.remove(sessionId) != null;
    if (_loops[sessionId]?.labelId == _tempLoopLabelId) {
      _clearLoop(sessionId);
    } else if (hadTemp) {
      _notifyLoopStateChanged();
    }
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
    _tempLoops.remove(sessionId);
    final trackPath = session.currentTrackPath;
    final resolved = trackPath.isNotEmpty
        ? _resolveSessionTrackKey(sessionId, trackPath)
        : null;
    _activateLoopRuntime(
      sessionId: sessionId,
      runtime: _TimeSegmentLoopRuntime.fromLabel(
        label,
        cachedTrackPath: resolved?.cacheable == true ? trackPath : null,
        cachedTrackKey: resolved?.cacheable == true ? resolved!.trackKey : null,
      ),
      seekIfOutside: resolved?.trackKey == label.trackKey,
    );
  }

  void _activateLoopRuntime({
    required String sessionId,
    required _TimeSegmentLoopRuntime runtime,
    required bool seekIfOutside,
  }) {
    final session = _playback.sessionById(sessionId);
    _loops[sessionId] = runtime;
    _syncBackgroundProgressRequirement();
    _bindPosition(sessionId);
    _syncNativeAbLoop(sessionId, runtime);
    if (seekIfOutside &&
        session != null &&
        !session.nativeStopAfterCurrentTrack &&
        !runtime.contains(session.position)) {
      _seekToStart(sessionId, runtime.start);
    }
    _notifyLoopStateChanged();
  }

  void _syncNativeAbLoop(String sessionId, _TimeSegmentLoopRuntime? runtime) {
    if (_disposed) return;
    unawaited(
      _playback.nativeRepository
          .setAbLoop(sessionId, start: runtime?.start, end: runtime?.end)
          .then((result) {
            if (_disposed) return;
            if (runtime != null && identical(_loops[sessionId], runtime)) {
              runtime.nativeEnforced = result.isOk && result.valueOrNull == true;
            }
          })
          .catchError((Object error, StackTrace stackTrace) {
            AppLogService.warning(
              'native_ab_loop_sync_failed',
              error: error,
              stackTrace: stackTrace,
            );
          }),
    );
  }

  void _notifyLoopStateChanged() {
    if (!_disposed && !_loopStateChanged.isClosed) {
      _loopStateChanged.add(null);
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
    await _loopStateChanged.close();
    await _playbackSubscription.cancel();
    await _clearAll();
  }

  void _bindPosition(String sessionId) {
    final session = _playback.sessionById(sessionId);
    if (session == null || identical(_bindings[sessionId]?.session, session)) {
      return;
    }
    unawaited(_unbind(sessionId));
    _bindings[sessionId] = (
      session: session,
      position: session.positionStream.listen(
        (position) => _handlePosition(sessionId, position),
      ),
      // EOF can arrive without another position sample.
      state: session.stateTransitionStream.listen((_) {
        if (session.completedByTrackStop) _clearLoop(sessionId);
      }),
    );
  }

  Future<void> _unbind(String sessionId) async {
    final binding = _bindings.remove(sessionId);
    if (binding != null) {
      await Future.wait([binding.position.cancel(), binding.state.cancel()]);
    }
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
    if (loop == null) return;
    final session = _playback.sessionById(sessionId);
    if (session == null ||
        !identical(session, _bindings[sessionId]?.session) ||
        session.completedByTrackStop ||
        !_matchesLoopTrackKey(sessionId, loop)) {
      _clearLoop(sessionId);
      return;
    }
    // Both fallback seeks and native overshoot recovery would prevent EOF.
    if (session.nativeStopAfterCurrentTrack) return;
    if (loop.nativeEnforced) {
      const overshootTolerance = Duration(milliseconds: 1500);
      if (position > loop.end + overshootTolerance &&
          !_pendingSeeks.contains(sessionId)) {
        loop.nativeEnforced = false;
        _syncNativeAbLoop(sessionId, loop);
        _seekToStart(sessionId, loop.start);
      }
      return;
    }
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
    for (final entry in _bindings.entries.toList()) {
      final session = _playback.sessionById(entry.key);
      if (!identical(session, entry.value.session) ||
          !_matchesLoopTrackKey(entry.key, _loops[entry.key]!)) {
        _clearLoop(entry.key);
      }
    }
  }

  void _clearLoop(String sessionId, {bool keepTempPoints = false}) {
    final removed = _loops.remove(sessionId);
    if (!keepTempPoints && removed?.labelId == _tempLoopLabelId) {
      _tempLoops.remove(sessionId);
    }
    _pendingSeeks.remove(sessionId);
    _syncBackgroundProgressRequirement();
    final owner = _bindings[sessionId]?.session;
    unawaited(_unbind(sessionId));
    if (removed != null) {
      if (owner != null && identical(owner, _playback.sessionById(sessionId))) {
        _syncNativeAbLoop(sessionId, null);
      }
      _notifyLoopStateChanged();
    }
  }

  Future<void> _clearAll() async {
    final sessionIds = _loops.keys.toList(growable: false);
    _loops.clear();
    _tempLoops.clear();
    _pendingSeeks.clear();
    for (final sessionId in sessionIds) {
      _syncNativeAbLoop(sessionId, null);
    }
    _syncBackgroundProgressRequirement();
    await Future.wait(_bindings.keys.toList().map(_unbind));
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
  bool nativeEnforced = false;

  bool contains(Duration position) => position >= start && position <= end;
}

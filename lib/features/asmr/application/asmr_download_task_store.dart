import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../core/media/path_matcher.dart';
import 'asmr_download_models.dart';
import 'asmr_download_internal_models.dart';
import 'asmr_download_serialization.dart';

const Duration _progressNotifyMinInterval = Duration(milliseconds: 120);

enum AsmrDownloadStoreOperation {
  uriReferenceVisit,
  liveProgressVisit,
  persistenceSnapshot,
}

typedef AsmrDownloadPersistenceSnapshot =
    PersistedDownloadTask Function(AsmrDownloadTaskSnapshot task);

/// Owns download task snapshots and every derived/published task state.
final class AsmrDownloadTaskStore {
  AsmrDownloadTaskStore({
    required bool persistTasks,
    this.speedLimitMB,
    required AsmrDownloadPersistenceSnapshot persistenceSnapshot,
    bool persistenceReady = true,
    Future<void> Function(String? payload)? persistenceWriter,
    Future<Directory> Function()? persistenceDirectoryProvider,
    void Function(AsmrDownloadStoreOperation operation)? operationObserver,
  }) : _operationObserver = operationObserver {
    _persistence = AsmrDownloadTaskPersistence(
      persistTasks: persistTasks,
      persistenceReady: persistenceReady,
      currentTasks: () => _tasks.values,
      persistenceSnapshot: persistenceSnapshot,
      persistenceWriter: persistenceWriter,
      persistenceDirectoryProvider: persistenceDirectoryProvider,
      onSnapshotCaptured: operationObserver == null
          ? null
          : () => operationObserver(
              AsmrDownloadStoreOperation.persistenceSnapshot,
            ),
    );
  }

  static const String tasksFileName = AsmrDownloadTaskPersistence.tasksFileName;
  static const String progressFileName =
      AsmrDownloadTaskPersistence.progressFileName;

  final void Function(AsmrDownloadStoreOperation operation)? _operationObserver;
  late final AsmrDownloadTaskPersistence _persistence;

  final Map<String, AsmrDownloadTaskSnapshot> _tasks = {};
  final Map<String, AsmrDownloadTaskSnapshot> _publishedTasks = {};
  final Map<String, int> _liveDownloadedBytes = {};
  final Map<String, Map<String, int>> _liveFileDownloadedBytes = {};
  final Map<String, Set<String>> _dirtyFileProgress = {};
  final Map<String, AsmrDownloadFileProgress> _pendingFileOutcomes = {};
  final Map<String, String> _persistedContentUriByWorkId = {};
  final Map<String, int> _persistedContentUriRefCounts = {};
  final Set<String> _pendingProgressWorkIds = {};

  final StreamController<int> _persistedUriReferenceRevisionController =
      StreamController<int>.broadcast(sync: true);
  final StreamController<List<String>> _taskIdsController =
      StreamController<List<String>>.broadcast(sync: true);
  final StreamController<({String workId, AsmrDownloadTaskSnapshot? task})>
  _taskChangesController =
      StreamController<
        ({String workId, AsmrDownloadTaskSnapshot? task})
      >.broadcast(sync: true);
  final StreamController<AsmrDownloadButtonViewState>
  _buttonViewStateController =
      StreamController<AsmrDownloadButtonViewState>.broadcast(sync: true);

  List<String> _taskIdsSnapshot = const [];
  Set<String> _persistedContentUris = const {};
  AsmrDownloadButtonViewState _publishedButtonViewState =
      const AsmrDownloadButtonViewState(visible: false, progress: null);
  int _aggregateTotalBytes = 0;
  int _aggregateDownloadedBytes = 0;
  int _aggregateUnknownSizeTasks = 0;
  int _aggregateTotalFiles = 0;
  double _aggregateProgressUnits = 0;
  int _persistedUriReferenceRevision = 0;
  Future<void>? _shutdownFuture;
  Timer? _deferredProgressNotifyTimer;
  DateTime? _lastProgressNotifyAt;
  bool _shutdown = false;

  List<AsmrDownloadTaskSnapshot> get tasks =>
      List<AsmrDownloadTaskSnapshot>.unmodifiable(_tasks.values);
  List<String> get taskIds => _taskIdsSnapshot;
  Iterable<MapEntry<String, AsmrDownloadTaskSnapshot>> get entries =>
      _tasks.entries;
  Iterable<AsmrDownloadTaskSnapshot> get values => _tasks.values;
  Future<void> get pendingPersistenceWrites => _persistence.pendingWrites;

  void markPersistenceReady({bool restoredFromFile = false}) =>
      _persistence.markReady(restoredFromFile: restoredFromFile);

  Future<({List<PersistedDownloadTask> tasks, bool fromFile})>
  restorePersistedTasks({
    Future<String?> Function()? reader,
    bool Function()? isDisposed,
  }) => _persistence.restorePersistedTasks(
    reader: reader,
    isDisposed: isDisposed,
  );

  void restoreTask(AsmrDownloadTaskSnapshot task) {
    final workId = task.work.workKey;
    this[workId] = task;
    _persistence.restoreTaskMetadata(task);
  }

  String? durableFileEntityTag(String workId, String relativePath) =>
      _persistence.durableFileEntityTag(workId, relativePath);

  bool isFileEntityTagDurable(
    String workId,
    String relativePath,
    String? tag,
  ) => _persistence.isFileEntityTagDurable(workId, relativePath, tag);

  bool isFileOutputPathDurable(
    String workId,
    String relativePath,
    String outputPath,
  ) => _persistence.isFileOutputPathDurable(workId, relativePath, outputPath);

  AsmrDownloadTaskSnapshot? operator [](String workId) => _tasks[workId];

  void operator []=(String workId, AsmrDownloadTaskSnapshot task) {
    if (_shutdown) return;
    // Preserve completion order in the persisted insertion-ordered map.
    if (task.status == AsmrDownloadTaskStatus.completed &&
        _tasks[workId]?.status != AsmrDownloadTaskStatus.completed) {
      _tasks.remove(workId);
    }
    _tasks[workId] = task;
  }

  AsmrDownloadTaskSnapshot? remove(String workId) {
    if (_shutdown) return null;
    _liveDownloadedBytes.remove(workId);
    _liveFileDownloadedBytes.remove(workId);
    _dirtyFileProgress.remove(workId);
    _pendingFileOutcomes.remove(workId);
    _samples.remove(workId);
    _received.remove(workId);
    // Guard against same-workId recreation before persistence flushes seeing
    // stale durability metadata from the removed task (or an in-flight write).
    _persistence.removeTaskMetadata(workId);
    return _tasks.remove(workId);
  }

  int get persistedUriReferenceRevision => _persistedUriReferenceRevision;
  Stream<int> get persistedUriReferenceRevisions =>
      _persistedUriReferenceRevisionController.stream;
  Set<String> get persistedContentUris => _persistedContentUris;

  Stream<List<String>> get taskIdsStream =>
      Stream<List<String>>.multi((events) {
        events.addSync(taskIds);
        final subscription = _taskIdsController.stream.listen(
          events.addSync,
          onError: events.addErrorSync,
          onDone: events.closeSync,
        );
        events.onCancel = subscription.cancel;
      }, isBroadcast: true);

  Stream<AsmrDownloadTaskSnapshot?> taskStream(String workId) =>
      Stream<AsmrDownloadTaskSnapshot?>.multi((events) {
        events.addSync(this[workId]);
        final subscription = _taskChangesController.stream
            .where((change) => change.workId == workId)
            .map((change) => change.task)
            .listen(
              events.addSync,
              onError: events.addErrorSync,
              onDone: events.closeSync,
            );
        events.onCancel = subscription.cancel;
      }, isBroadcast: true);

  Stream<AsmrDownloadButtonViewState> get buttonViewStateStream =>
      Stream<AsmrDownloadButtonViewState>.multi((events) {
        events.addSync(buttonViewState);
        final subscription = _buttonViewStateController.stream.listen(
          events.addSync,
          onError: events.addErrorSync,
          onDone: events.closeSync,
        );
        events.onCancel = subscription.cancel;
      }, isBroadcast: true);

  AsmrDownloadButtonViewState get buttonViewState {
    if (_taskIdsSnapshot.isEmpty) {
      return const AsmrDownloadButtonViewState(visible: false, progress: null);
    }
    final double? progress;
    if (_aggregateUnknownSizeTasks > 0) {
      progress = _aggregateTotalFiles > 0
          ? (_aggregateProgressUnits / _aggregateTotalFiles).clamp(0.0, 1.0)
          : null;
    } else {
      progress = _aggregateTotalBytes > 0
          ? (_aggregateDownloadedBytes / _aggregateTotalBytes).clamp(0.0, 1.0)
          : null;
    }
    return AsmrDownloadButtonViewState(
      visible: true,
      progress: AsmrDownloadButtonViewState.quantizeProgress(progress),
    );
  }

  void notifyTaskChanged({
    bool progressOnly = false,
    bool forcePersistedUriReferenceRevision = false,
    Set<String>? changedWorkIds,
  }) {
    if (_shutdown) return;
    _deferredProgressNotifyTimer?.cancel();
    _deferredProgressNotifyTimer = null;
    final workIds = changedWorkIds == null
        ? null
        : <String>{...changedWorkIds, ..._pendingProgressWorkIds};
    _pendingProgressWorkIds.clear();
    _publishLiveProgress(workIds);
    final changedIds = workIds ?? _allChangedTaskIds();
    _syncPersistedUriReferences(
      changedIds,
      forceRevision: forcePersistedUriReferenceRevision,
    );
    if (!progressOnly) {
      final previousTaskIds = _taskIdsSnapshot;
      _refreshTaskIdsSnapshot();
      if (!identical(previousTaskIds, _taskIdsSnapshot)) {
        _taskIdsController.add(_taskIdsSnapshot);
      }
    }
    _publishChangedTasks(changedIds);
    _lastProgressNotifyAt = DateTime.now();
    if (progressOnly) {
      _persistence.scheduleProgress();
    } else {
      _persistence.scheduleStructural();
    }
  }

  void notifyProgressChanged(String workId) {
    if (_shutdown) return;
    _pendingProgressWorkIds.add(workId);
    final now = DateTime.now();
    final elapsed = _lastProgressNotifyAt == null
        ? _progressNotifyMinInterval
        : now.difference(_lastProgressNotifyAt!);
    if (elapsed >= _progressNotifyMinInterval) {
      flushPendingProgressNotifications();
      return;
    }
    _deferredProgressNotifyTimer ??= Timer(
      _progressNotifyMinInterval - elapsed,
      flushPendingProgressNotifications,
    );
  }

  void flushPendingProgressNotifications() {
    _deferredProgressNotifyTimer?.cancel();
    _deferredProgressNotifyTimer = null;
    if (_pendingProgressWorkIds.isEmpty) return;
    final changedWorkIds = Set<String>.of(_pendingProgressWorkIds);
    _pendingProgressWorkIds.clear();
    notifyTaskChanged(progressOnly: true, changedWorkIds: changedWorkIds);
  }

  void recordFileOutcome(String workId, AsmrDownloadFileProgress progress) {
    if (_shutdown) return;
    _pendingFileOutcomes[workId] = progress;
    notifyProgressChanged(workId);
  }

  void flushFileOutcomes(String workId) {
    if (_pendingFileOutcomes.containsKey(workId)) {
      _publishLiveProgress({workId});
    }
  }

  final int Function()? speedLimitMB;
  final _clock = Stopwatch()..start();
  int _availableAt = 0;
  final _samples = <String, List<(int, int)>>{};
  final _received = <String, int>{};
  Timer? _sampling;

  // Reserve time synchronously so parallel responses share one bandwidth limit.
  FutureOr<List<int>> pace(List<int> chunk) {
    final limit = speedLimitMB?.call() ?? 0;
    if (limit <= 0) {
      _availableAt = 0;
      return chunk;
    }
    final now = _clock.elapsedMicroseconds;
    if (_availableAt < now) _availableAt = now;
    _availableAt += (chunk.length * 1000000 / (limit * 1024 * 1024)).ceil();
    return Future.delayed(
      Duration(microseconds: _availableAt - now),
      () => chunk,
    );
  }

  void _sampleRates(Timer timer) {
    final now = _clock.elapsedMilliseconds;
    final changed = <String>{};
    final stale = <String>[];
    for (final entry in _samples.entries) {
      final id = entry.key;
      final task = this[id];
      if (task == null || task.status != AsmrDownloadTaskStatus.downloading) {
        stale.add(id);
        continue;
      }
      final samples = entry.value..add((now, _received[id]!));
      while (samples.length > 2 && now - samples[1].$1 >= 2500) {
        samples.removeAt(0);
      }
      final elapsed = now - samples.first.$1;
      if (elapsed < 250) continue;
      final rate = (samples.last.$2 - samples.first.$2) * 1000 ~/ elapsed;
      if (rate == task.bytesPerSecond) continue;
      this[id] = task.copyWith(bytesPerSecond: rate);
      changed.add(id);
    }
    for (final id in stale) {
      _samples.remove(id);
      _received.remove(id);
    }
    if (changed.isNotEmpty) _publishChangedTasks(changed);
    if (_samples.isEmpty) {
      timer.cancel();
      _sampling = null;
    }
  }

  void recordReceivedBytes(String workId, int chunkLength) {
    if (_shutdown || chunkLength <= 0) return;
    if (this[workId]?.status == AsmrDownloadTaskStatus.downloading) {
      _samples.putIfAbsent(workId, () => [(_clock.elapsedMilliseconds, 0)]);
      _received[workId] = (_received[workId] ?? 0) + chunkLength;
      _sampling ??= Timer.periodic(
        const Duration(milliseconds: 500),
        _sampleRates,
      );
    }
  }

  void recordDownloadChunk(
    String workId,
    String relativePath,
    int chunkLength,
    int fileDownloadedBytes,
  ) {
    if (_shutdown) return;
    final task = this[workId];
    if (task == null || chunkLength <= 0) return;
    recordReceivedBytes(workId, chunkLength);
    setLiveDownloadedBytes(
      workId,
      (_liveDownloadedBytes[workId] ?? task.downloadedBytes) + chunkLength,
    );
    final fileProgress = _liveFileDownloadedBytes.putIfAbsent(
      workId,
      () => Map<String, int>.from(task.fileDownloadedBytes),
    );
    fileProgress[relativePath] = fileDownloadedBytes;
    _dirtyFileProgress.putIfAbsent(workId, () => {}).add(relativePath);
    notifyProgressChanged(workId);
  }

  void reconcileLiveFileProgress(
    String workId,
    String relativePath,
    int actualBytes,
  ) {
    final task = this[workId];
    if (_shutdown || task == null) return;
    final fileProgress = liveFileDownloadedBytes(
      workId,
      fallback: task.fileDownloadedBytes,
    );
    final previous = fileProgress[relativePath] ?? 0;
    if (previous == actualBytes) return;
    final next =
        (liveDownloadedBytes(workId) ?? task.downloadedBytes) +
        actualBytes -
        previous;
    setLiveDownloadedBytes(workId, next < 0 ? 0 : next);
    fileProgress[relativePath] = actualBytes;
    _dirtyFileProgress.putIfAbsent(workId, () => {}).add(relativePath);
    notifyProgressChanged(workId);
  }

  int? liveDownloadedBytes(String workId) => _liveDownloadedBytes[workId];

  void setLiveDownloadedBytes(String workId, int value) {
    final task = this[workId];
    final maxBytes =
        task != null && task.totalBytes > 0 && !task.hasUnknownFileSizes
        ? task.totalBytes
        : null;
    _liveDownloadedBytes[workId] = maxBytes != null && value > maxBytes
        ? maxBytes
        : value;
  }

  Map<String, int> liveFileDownloadedBytes(
    String workId, {
    Map<String, int> fallback = const {},
  }) => _liveFileDownloadedBytes.putIfAbsent(
    workId,
    () => Map<String, int>.from(fallback),
  );

  void setLiveFileProgress(String workId, String relativePath, int? bytes) {
    final progress = liveFileDownloadedBytes(workId);
    if (progress[relativePath] == bytes) return;
    if (bytes == null) {
      progress.remove(relativePath);
    } else {
      progress[relativePath] = bytes;
    }
    _dirtyFileProgress.putIfAbsent(workId, () => {}).add(relativePath);
  }

  void setLiveFileDownloadedBytes(String workId, Map<String, int> value) {
    final snapshot = this[workId]?.fileDownloadedBytes;
    if (snapshot != null) {
      final dirty = _dirtyFileProgress.putIfAbsent(workId, () => {});
      for (final key in {...snapshot.keys, ...value.keys}) {
        if (snapshot[key] != value[key]) dirty.add(key);
      }
    }
    _liveFileDownloadedBytes[workId] = Map.of(value);
  }

  void removeLiveProgress(String workId) {
    _liveDownloadedBytes.remove(workId);
    _liveFileDownloadedBytes.remove(workId);
    _dirtyFileProgress.remove(workId);
    _pendingFileOutcomes.remove(workId);
  }

  List<String> trimCompletedHistory({Set<String> retainedWorkIds = const {}}) {
    final obsoleteTaskIds = _tasks.entries
        .where(
          (entry) => entry.value.status == AsmrDownloadTaskStatus.completed,
        )
        .map((entry) => entry.key)
        .toList()
        .reversed
        .skip(50)
        .where((id) => !retainedWorkIds.contains(id))
        .toList(growable: false);
    for (final obsoleteWorkId in obsoleteTaskIds) {
      remove(obsoleteWorkId);
    }
    return obsoleteTaskIds;
  }

  Future<void> flushPersistence() async {
    if (_shutdown) return _persistence.pendingWrites;
    _publishLiveProgress();
    await _persistence.flushNow();
  }

  @visibleForTesting
  Future<void> runStructuralPersistenceForTesting() =>
      // ignore: invalid_use_of_visible_for_testing_member
      _persistence.runStructuralForTesting();

  @visibleForTesting
  Future<void> runProgressCheckpointForTesting() =>
      // ignore: invalid_use_of_visible_for_testing_member
      _persistence.runProgressCheckpointForTesting();

  Future<void> shutdown({Iterable<String> pauseWorkIds = const []}) =>
      _shutdownFuture ??= _shutdownOnce(pauseWorkIds);

  Future<void> _shutdownOnce(Iterable<String> pauseWorkIds) async {
    if (_shutdown) return _persistence.pendingWrites;
    _persistence.cancelTimers();
    _deferredProgressNotifyTimer?.cancel();
    _deferredProgressNotifyTimer = null;
    _pendingProgressWorkIds.clear();
    _publishLiveProgress();
    for (final workId in pauseWorkIds) {
      final task = this[workId];
      if (task != null &&
          (task.status == AsmrDownloadTaskStatus.idle ||
              task.status == AsmrDownloadTaskStatus.preparing ||
              task.status == AsmrDownloadTaskStatus.downloading)) {
        this[workId] = task.copyWith(
          status: AsmrDownloadTaskStatus.paused,
          fileRetryAttempts: const {},
          manuallyRetryingFilePaths: const {},
          message: 'paused',
        );
      }
    }
    final finalWrite = _persistence.flushNow();
    _shutdown = true;
    _sampling?.cancel();
    _sampling = null;
    _samples.clear();
    _received.clear();
    _liveDownloadedBytes.clear();
    _liveFileDownloadedBytes.clear();
    _dirtyFileProgress.clear();
    _pendingFileOutcomes.clear();
    try {
      await finalWrite;
    } finally {
      await Future.wait<void>([
        _persistedUriReferenceRevisionController.close(),
        _taskIdsController.close(),
        _taskChangesController.close(),
        _buttonViewStateController.close(),
      ]);
    }
  }

  void _syncPersistedUriReferences(
    Set<String> workIds, {
    required bool forceRevision,
  }) {
    var membershipChanged = false;
    for (final workId in workIds) {
      _operationObserver?.call(AsmrDownloadStoreOperation.uriReferenceVisit);
      final previous = _persistedContentUriByWorkId[workId];
      final task = this[workId];
      final next =
          task != null && PathMatcher.isContentUri(task.destinationRoot)
          ? task.destinationRoot
          : null;
      if (previous == next) continue;
      if (previous != null) {
        final remaining = (_persistedContentUriRefCounts[previous] ?? 1) - 1;
        if (remaining <= 0) {
          _persistedContentUriRefCounts.remove(previous);
          membershipChanged = true;
        } else {
          _persistedContentUriRefCounts[previous] = remaining;
        }
        _persistedContentUriByWorkId.remove(workId);
      }
      if (next != null) {
        final previousCount = _persistedContentUriRefCounts[next] ?? 0;
        _persistedContentUriRefCounts[next] = previousCount + 1;
        _persistedContentUriByWorkId[workId] = next;
        membershipChanged = membershipChanged || previousCount == 0;
      }
    }
    if (!membershipChanged && !forceRevision) return;
    if (membershipChanged) {
      _persistedContentUris = Set<String>.unmodifiable(
        _persistedContentUriRefCounts.keys,
      );
    }
    _persistedUriReferenceRevision += 1;
    _persistedUriReferenceRevisionController.add(
      _persistedUriReferenceRevision,
    );
  }

  Set<String> _allChangedTaskIds() {
    final taskIds = <String>{..._publishedTasks.keys, ..._tasks.keys};
    taskIds.removeWhere(
      (workId) => identical(_publishedTasks[workId], _tasks[workId]),
    );
    return taskIds;
  }

  void _publishChangedTasks(Set<String> workIds) {
    for (final workId in workIds) {
      final previous = _publishedTasks[workId];
      final next = this[workId];
      if (next?.status != AsmrDownloadTaskStatus.downloading) {
        _samples.remove(workId);
        _received.remove(workId);
      }
      _subtractAggregate(previous);
      _addAggregate(next);
      if (next == null) {
        _publishedTasks.remove(workId);
      } else {
        _publishedTasks[workId] = next;
      }
      _taskChangesController.add((workId: workId, task: next));
    }
    if (_samples.isEmpty) {
      _sampling?.cancel();
      _sampling = null;
    }
    final buttonState = buttonViewState;
    if (buttonState != _publishedButtonViewState) {
      _publishedButtonViewState = buttonState;
      _buttonViewStateController.add(buttonState);
    }
  }

  void _subtractAggregate(AsmrDownloadTaskSnapshot? task) {
    if (!_contributesToAggregate(task)) return;
    _aggregateTotalBytes -= task!.totalBytes;
    _aggregateDownloadedBytes -= task.downloadedBytes;
    if (task.hasUnknownFileSizes) _aggregateUnknownSizeTasks--;
    _aggregateTotalFiles -= task.totalFiles;
    _aggregateProgressUnits -= (task.progress ?? 0) * task.totalFiles;
  }

  void _addAggregate(AsmrDownloadTaskSnapshot? task) {
    if (!_contributesToAggregate(task)) return;
    _aggregateTotalBytes += task!.totalBytes;
    _aggregateDownloadedBytes += task.downloadedBytes;
    if (task.hasUnknownFileSizes) _aggregateUnknownSizeTasks++;
    _aggregateTotalFiles += task.totalFiles;
    _aggregateProgressUnits += (task.progress ?? 0) * task.totalFiles;
  }

  bool _contributesToAggregate(AsmrDownloadTaskSnapshot? task) =>
      task != null && task.isActive;

  void _refreshTaskIdsSnapshot() {
    final taskIds = <String>[];
    final completed = <String>[];
    for (final entry in _tasks.entries) {
      if (entry.value.status == AsmrDownloadTaskStatus.completed) {
        completed.add(entry.key);
      } else {
        taskIds.add(entry.key);
      }
    }
    taskIds.addAll(completed.reversed);
    if (listEquals(taskIds, _taskIdsSnapshot)) return;
    _taskIdsSnapshot = List<String>.unmodifiable(taskIds);
  }

  void _publishLiveProgress([Set<String>? workIds]) {
    for (final workId in workIds ?? _liveDownloadedBytes.keys) {
      _operationObserver?.call(AsmrDownloadStoreOperation.liveProgressVisit);
      final downloadedBytes = _liveDownloadedBytes[workId];
      final task = this[workId];
      final outcome = _pendingFileOutcomes.remove(workId);
      if (task == null || downloadedBytes == null) continue;
      final changedFiles = _dirtyFileProgress.remove(workId);
      final liveFiles = _liveFileDownloadedBytes[workId];
      final fileDownloadedBytes = changedFiles == null
          ? task.fileDownloadedBytes
          : task.mergeFileProgress({
              for (final path in changedFiles) path: liveFiles?[path],
            });
      final effectiveDownloadedBytes =
          task.totalBytes > 0 &&
              !task.hasUnknownFileSizes &&
              downloadedBytes > task.totalBytes
          ? task.totalBytes
          : downloadedBytes;
      if (outcome == null &&
          task.downloadedBytes == effectiveDownloadedBytes &&
          identical(task.fileDownloadedBytes, fileDownloadedBytes)) {
        continue;
      }
      this[workId] = task.copyWith(
        completedFiles: outcome?.completed,
        skippedFiles: outcome?.skipped,
        failedFiles: outcome?.failed,
        downloadedBytes: effectiveDownloadedBytes,
        fileDownloadedBytes: fileDownloadedBytes,
        completedFilePaths: outcome?.completedFilePaths,
        skippedFilePaths: outcome?.skippedFilePaths,
        failedFilePaths: outcome?.failedFilePaths,
        manuallyRetryingFilePaths: outcome?.manuallyRetryingFilePaths,
      );
      // Byte checkpoints omit file outcomes, so commit those in the task file.
      if (outcome != null) _persistence.scheduleStructural();
    }
  }
}

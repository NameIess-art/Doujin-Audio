import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/persistence/json_document_store.dart';
import '../domain/asmr_download.dart';
import '../domain/asmr_models.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../../core/media/audio_detail_json_codec.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../library/application/dlsite_metadata_service.dart'
    show DlsiteRequestCancellation;
import 'asmr_download_models.dart';
import 'asmr_download_selection.dart';
import '../../settings/application/settings_state.dart';
import 'asmr_download_task_store.dart';
import 'asmr_download_subtitles.dart';
import 'asmr_download_serialization.dart';

import 'asmr_download_planner.dart';
import 'asmr_download_transfer_executor.dart';
import 'asmr_download_cleanup.dart';
import 'asmr_download_internal_models.dart';

export 'asmr_download_models.dart';
export 'asmr_download_task_store.dart' show AsmrDownloadStoreOperation;

export 'asmr_download_io.dart'
    show
        asmrMediaRequestHeadersForUrl,
        isValidDownloadContentRange,
        commitLocalDownloadedFile,
        LocalFileRename;

part 'asmr_download_manager_testing.dart';

class AsmrDownloadManager {
  AsmrDownloadManager({
    FileCachePlatformGateway? fileCacheGateway,
    DownloadSubtitleReader? subtitles,
    JsonDocumentStore? jsonDocumentStore,
    Future<DlsiteMetadata> Function(String rjCode)? metadataLookup,
    Future<Directory> Function()? temporaryDirectoryProvider,
    Future<Directory> Function()? stagingDirectoryProvider,
    Duration automaticFileRetryDelay = const Duration(seconds: 2),
    int maxConcurrentDownloads = kDefaultAsmrDownloadThreadCount,
    int Function()? speedLimitMB,
    bool persistTasks = true,
    @visibleForTesting
    Future<void> Function(String? payload)? persistenceWriter,
    @visibleForTesting Future<String?> Function()? persistenceReader,
    @visibleForTesting
    Future<Directory> Function()? persistenceDirectoryProvider,
    @visibleForTesting
    void Function(AsmrDownloadStoreOperation operation)? storeOperationObserver,
  }) : _fileCacheGateway =
           fileCacheGateway ?? FileCachePlatformGateway.instance,
       _maxConcurrentDownloads = normalizeAsmrDownloadThreadCount(
         maxConcurrentDownloads,
       ),
       _persistenceReader = persistenceReader,
       _metadataLookup = metadataLookup,
       _subtitles = subtitles,
       _persistTasks = persistTasks {
    _outputs = AsmrDownloadOutputStore(
      fileCacheGateway: _fileCacheGateway,
      jsonDocumentStore:
          jsonDocumentStore ??
          DefaultJsonDocumentStore(platformGateway: _fileCacheGateway),
      stagingDirectoryProvider:
          stagingDirectoryProvider ??
          temporaryDirectoryProvider ??
          getApplicationSupportDirectory,
    );
    _store = AsmrDownloadTaskStore(
      speedLimitMB: speedLimitMB,
      persistTasks: persistTasks,
      persistenceReady: !persistTasks,
      persistenceWriter: persistenceWriter,
      persistenceDirectoryProvider: persistenceDirectoryProvider,
      persistenceSnapshot: _outputs.capturePersistenceSnapshot,
      operationObserver: storeOperationObserver,
    );
    _transfers = AsmrDownloadTransferExecutor(
      store: _store,
      outputs: _outputs,
      automaticFileRetryDelay: automaticFileRetryDelay,
    );
  }

  final FileCachePlatformGateway _fileCacheGateway;
  final DownloadSubtitleReader? _subtitles;
  static const AudioDetailJsonCodec _audioDetailJsonCodec =
      AudioDetailJsonCodec();
  final bool _persistTasks;
  final Future<String?> Function()? _persistenceReader;
  final Future<DlsiteMetadata> Function(String rjCode)? _metadataLookup;
  late final AsmrDownloadTaskStore _store;
  final StreamController<AsmrDownloadTaskSnapshot> _completedTasksController =
      StreamController<AsmrDownloadTaskSnapshot>.broadcast();
  final List<String> _queue = [];
  final Set<String> _startingTasks = {};
  final Map<String, Future<void>> _startingTaskFutures = {};
  final Set<String> _activeTasks = {};
  final Map<String, Future<void>> _taskRemovals = {};
  final Map<String, AsmrDownloadTaskSnapshot> _removalsAwaitingPersistence = {};
  final Map<String, List<PlannedDownloadFile>> _plannedFilesMap = {};
  final Map<String, Set<String>> _manualRetryOnlyPaths = {};

  late final AsmrDownloadOutputStore _outputs;
  static const _planner = AsmrDownloadPlanner();

  late final AsmrDownloadTransferExecutor _transfers;
  int _maxConcurrentDownloads;

  bool _disposed = false;
  bool _initialized = false;
  Future<void>? _initializationFuture;
  Future<void>? _shutdownFuture;
  Object? _initializationError;

  Future<String?> completedAudioPath(
    String workKey,
    String relativePath,
  ) async {
    final task = getTask(workKey);
    if (task == null) return null;
    final flattened = PathDisplay.withoutJapaneseAsmrSiteFolder(relativePath);
    final item = [
      relativePath,
      flattened,
    ].where(task.completedFilePaths.contains).firstOrNull;
    if (item == null) return null;
    try {
      final target = _planner.joinFolderPath(
        task.workRootPath,
        task.actualOutputPaths[item] ?? item,
      );
      final output = await _outputs.inspectOutput(
        target,
        item,
        task: task,
        requireLocal: true,
      );
      return output != null && output.valid ? output.path : null;
    } on Exception {
      return null;
    }
  }

  @visibleForTesting
  void debugRecordCommittedOutput(
    String workId,
    String target,
    List<int> bytes,
  ) {
    _outputs.recordCreatedBytes(workId, target, bytes);
  }

  // The subtitle writer chooses the primary or alternate filename and adds
  // only newly created paths. Bind that choice to the original source bytes.
  Stream<DownloadSubtitle> _trackedSubtitles(
    AsmrDownloadTaskSnapshot task,
    DownloadSubtitleReader read,
  ) async* {
    final id = task.work.workKey;
    final paths = _outputs.createdOutputPaths[id]!;
    await for (final subtitle in read(task)) {
      final count = paths.length;
      yield subtitle;
      if (paths.length > count) {
        _outputs.recordCreatedBytes(id, paths.last, subtitle.bytes);
      }
    }
  }

  List<AsmrDownloadTaskSnapshot> get tasks => _store.tasks;
  List<String> get taskIds => _store.taskIds;
  AsmrDownloadTaskSnapshot? getTask(String workId) => _store[workId];
  Stream<List<String>> get taskIdsStream => _store.taskIdsStream;
  Stream<AsmrDownloadTaskSnapshot?> taskStream(String workId) =>
      _store.taskStream(workId);
  Stream<AsmrDownloadButtonViewState> get buttonViewStateStream =>
      _store.buttonViewStateStream;
  Stream<AsmrDownloadTaskSnapshot> get completedTasks =>
      _completedTasksController.stream;

  void setMaxConcurrentDownloads(int count) {
    final normalized = normalizeAsmrDownloadThreadCount(count);
    if (_maxConcurrentDownloads == normalized) return;
    _maxConcurrentDownloads = normalized;
    _processQueue();
  }

  bool get hasLiveTask => _activeTasks.isNotEmpty || _queue.isNotEmpty;
  bool get persistedUriReferencesReady => _initialized;
  Object? get initializationError => _initializationError;
  int get persistedUriReferenceRevision => _store.persistedUriReferenceRevision;
  Stream<int> get persistedUriReferenceRevisions =>
      _store.persistedUriReferenceRevisions;
  Set<String> get persistedContentUris => _store.persistedContentUris;
  AsmrDownloadButtonViewState get buttonViewState => _store.buttonViewState;

  AsmrDownloadTaskShellViewState get taskShellViewState =>
      AsmrDownloadTaskShellViewState(
        hasTask: _store.taskIds.isNotEmpty,
        isActive: hasLiveTask,
      );

  Future<void> initialize() {
    if (_disposed) return Future<void>.value();
    final pending = _initializationFuture;
    if (pending != null) return pending;
    _initializationError = null;
    return _initializationFuture = _initializeOnce().then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (_shutdownFuture == null) _initializationFuture = null;
        _initializationError = error;
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
  }

  Future<void> _initializeOnce() async {
    var restoredFromFile = false;
    if (_persistTasks) {
      restoredFromFile = await _restorePersistedTasksFromPreferences();
    }
    if (_disposed) return;
    _trimCompletedHistory();
    _initialized = true;
    _store.markPersistenceReady(restoredFromFile: restoredFromFile);
    _store.notifyTaskChanged(forcePersistedUriReferenceRevision: true);
  }

  Future<String?> pickDestinationFolder({String? dialogTitle}) =>
      _outputs.pickDestinationFolder(dialogTitle: dialogTitle);

  Future<bool> destinationExists(String folderPath) =>
      _outputs.destinationExists(folderPath);

  Future<void> _runTaskRemoval(
    String workId,
    Future<void> Function() operation,
  ) {
    final existing = _taskRemovals[workId];
    if (existing != null) return existing;
    if (_disposed || _shutdownFuture != null) return Future<void>.value();
    late final Future<void> pending;
    pending = Future<void>.sync(operation).whenComplete(() {
      _taskRemovals.remove(workId);
    });
    _taskRemovals[workId] = pending;
    return pending;
  }

  Future<void> clearCompleted(Iterable<String> visibleIds) async {
    if (_disposed || _shutdownFuture != null) return;
    final completed = <String, AsmrDownloadTaskSnapshot>{};
    for (final id in visibleIds) {
      final task = _store[id];
      if (task?.status == AsmrDownloadTaskStatus.completed &&
          _canScheduleTask(id)) {
        completed[id] = task!;
      }
    }
    if (completed.isEmpty) return;
    // Retire history in a single write, without touching downloaded files or staging.
    final ids = completed.keys.toSet();
    _removalsAwaitingPersistence.addAll(completed);
    for (final id in ids) {
      _store.remove(id);
    }
    _store.notifyTaskChanged(changedWorkIds: ids);
    try {
      await flushPersistence();
      for (final id in ids) {
        if (_store[id] != null) continue;
        _outputs.forgetTask(id);
      }
    } catch (_) {
      for (final entry in completed.entries) {
        if (_store[entry.key] == null) _store[entry.key] = entry.value;
      }
      _store.notifyTaskChanged(changedWorkIds: ids);
      rethrow;
    } finally {
      for (final id in ids) {
        _removalsAwaitingPersistence.remove(id);
      }
    }
  }

  Future<void> cancelTask(
    String workId, {
    bool deleteDownloaded = true,
    Object? expectedInstanceId,
  }) => _runTaskRemoval(
    workId,
    () => _cancelTask(
      workId,
      deleteDownloaded: deleteDownloaded,
      expectedInstanceId: expectedInstanceId,
    ),
  );

  Future<void> _cancelTask(
    String workId, {
    required bool deleteDownloaded,
    required Object? expectedInstanceId,
  }) async {
    if (_disposed || _shutdownFuture != null) return;
    await initialize();
    if (_disposed || _shutdownFuture != null) return;
    final task = _store[workId];
    if (task == null ||
        (expectedInstanceId != null && task.instanceId != expectedInstanceId)) {
      return;
    }

    final wasQueued = _queue.remove(workId);
    final wasActive = _activeTasks.contains(workId);
    if (wasActive) {
      _transfers.cancel(workId);
      _store[workId] = task.copyWith(message: 'canceling');
      _store.notifyTaskChanged();
      await _transfers.waitFor(workId);
    }
    // Ownership includes any outputs committed while cancellation drained.
    await _finishTaskRemoval(
      _store[workId] ?? task,
      deleteDownloaded:
          deleteDownloaded &&
          (wasQueued ||
              wasActive ||
              task.status == AsmrDownloadTaskStatus.failed ||
              task.status == AsmrDownloadTaskStatus.paused),
      pruneEmptyDirectories: false,
    );
  }

  void _removeTask(String workId) {
    _manualRetryOnlyPaths.remove(workId);
    _plannedFilesMap.remove(workId);
    _outputs.forgetTask(workId);
    if (_store.remove(workId) != null) {
      _store.notifyTaskChanged();
    }
  }

  Future<void> _discardTaskStaging(AsmrDownloadTaskSnapshot task) =>
      _outputs.discardTaskStaging(
        task,
        _planner.collectTaskFiles(task),
        _outputs.createdOutputPaths[task.work.workKey] ?? const {},
      );

  Future<void> deleteTask(String workId, {Object? expectedInstanceId}) =>
      _runTaskRemoval(workId, () => _deleteTask(workId, expectedInstanceId));

  Future<void> _deleteTask(String workId, Object? expectedInstanceId) async {
    if (_disposed || _shutdownFuture != null) return;
    if (!_initialized) await initialize();
    while (!_disposed && _shutdownFuture == null) {
      final starting = _startingTaskFutures[workId];
      if (starting == null) break;
      await starting;
    }
    if (_disposed || _shutdownFuture != null) return;
    final current = _store[workId];
    if (current == null ||
        (expectedInstanceId != null &&
            current.instanceId != expectedInstanceId) ||
        !_startingTasks.add(workId)) {
      return;
    }
    try {
      // An already-issued commit can still create output while interruption
      // drains. Keep its ownership until every deletion has succeeded.
      await pauseTask(workId);
      final task = _store[workId];
      if (task == null || _disposed || _shutdownFuture != null) return;
      await _finishTaskRemoval(task, deleteDownloaded: true);
    } finally {
      _startingTasks.remove(workId);
    }
  }

  Future<void> _finishTaskRemoval(
    AsmrDownloadTaskSnapshot task, {
    required bool deleteDownloaded,
    bool pruneEmptyDirectories = true,
  }) async {
    final workId = task.work.workKey;
    try {
      if (deleteDownloaded) {
        await _outputs.deleteTaskDownloadedFiles(
          task,
          pruneEmptyDirectories: pruneEmptyDirectories,
        );
      }
      await _discardTaskStaging(task);
      // Keep the destination claimed until removal is durable. A failed write
      // restores the task and may still leave it responsible for its outputs.
      _removalsAwaitingPersistence[workId] = task;
      _store.remove(workId);
      _store.notifyTaskChanged(changedWorkIds: {workId});
      await flushPersistence();
      _removeTask(workId);
    } catch (error) {
      _store[workId] = task.copyWith(
        status: AsmrDownloadTaskStatus.failed,
        message: 'failed',
        error: error.toString(),
      );
      _store.notifyTaskChanged(changedWorkIds: {workId});
      await flushPersistence();
      rethrow;
    } finally {
      _removalsAwaitingPersistence.remove(workId);
    }
  }

  Future<void> pauseTask(String workId, {Object? expectedInstanceId}) async {
    if (_disposed || _shutdownFuture != null) return;
    await initialize();
    if (_disposed || _shutdownFuture != null) return;
    final task = _store[workId];
    if (task == null) return;
    if (expectedInstanceId != null && task.instanceId != expectedInstanceId) {
      return;
    }

    if (_activeTasks.contains(workId)) {
      _transfers.pause(workId);
      await _transfers.waitFor(workId);
      await flushPersistence();
    } else if (_queue.contains(workId)) {
      _queue.remove(workId);
      _manualRetryOnlyPaths.remove(workId);
      _plannedFilesMap.remove(workId);
      _store[workId] = task.copyWith(
        status: AsmrDownloadTaskStatus.paused,
        fileRetryAttempts: const <String, int>{},
        manuallyRetryingFilePaths: const <String>{},
        message: 'paused',
      );
      _store.notifyTaskChanged();
      await flushPersistence();
    }
  }

  Future<void> pauseAllTasks() async {
    if (_disposed || _shutdownFuture != null) return;
    await initialize();
    if (_disposed || _shutdownFuture != null) return;

    final queuedWorkIds = List<String>.of(_queue);
    _queue.clear();
    for (final workId in queuedWorkIds) {
      _manualRetryOnlyPaths.remove(workId);
      _plannedFilesMap.remove(workId);
      final task = _store[workId];
      if (task == null) continue;
      _store[workId] = task.copyWith(
        status: AsmrDownloadTaskStatus.paused,
        fileRetryAttempts: const <String, int>{},
        manuallyRetryingFilePaths: const <String>{},
        message: 'paused',
      );
    }

    final activeWorkIds = List<String>.of(_activeTasks);
    for (final workId in activeWorkIds) {
      _transfers.pause(workId);
    }
    if (queuedWorkIds.isNotEmpty || activeWorkIds.isNotEmpty) {
      _store.notifyTaskChanged();
    }

    await Future.wait<void>(
      activeWorkIds.map((workId) => _transfers.waitFor(workId)),
    );
    await flushPersistence();
  }

  Future<int> enqueueDefaults(
    List<AsmrWork> works, {
    required SettingsState settings,
    required String destination,
    required Future<List<AsmrTrackFile>> Function(AsmrWork) loadTree,
    required bool Function(String) pendingRemoval,
  }) async {
    await initialize();
    var added = 0;
    for (final work in works) {
      if (_disposed || _shutdownFuture != null) break;
      final id = work.workKey;
      bool unavailable() {
        final existing = getTask(id);
        return pendingRemoval(id) ||
            _startingTasks.contains(id) ||
            _taskRemovals.containsKey(id) ||
            (existing != null &&
                existing.status != AsmrDownloadTaskStatus.failed);
      }

      if (unavailable()) continue;
      try {
        final selection = await AsmrDownloadSelectionModel.prepareForWork(
          work,
          await loadTree(work),
        );
        selection.applyDefaults(settings.asmrDownloadGroups);
        final roots = selection.selectedDownloadRoots();
        if (roots.isEmpty || unavailable()) continue;
        await startDownload(
          work: work,
          selectedRoots: roots,
          destinationRoot: destination,
          conflictPolicy: settings.asmrDownloadConflictPolicy,
          saveMetadata: settings.asmrDownloadSaveMetadata,
          saveCover: settings.asmrDownloadSaveCover,
          automaticFileRetryCount: settings.asmrDownloadRetryCount,
          folderNameFields: settings.asmrDownloadFolderNameFields,
        );
        if (getTask(id) != null) added++;
      } catch (error, stack) {
        AppLogService.warning(
          'asmr_batch_enqueue_failed',
          error: error,
          stackTrace: stack,
        );
      }
    }
    return added;
  }

  Future<void> startDownload({
    required AsmrWork work,
    required List<AsmrTrackFile> selectedRoots,
    required String destinationRoot,
    required AsmrDownloadConflictPolicy conflictPolicy,
    bool saveMetadata = true,
    bool saveCover = true,
    int automaticFileRetryCount = kDefaultAsmrDownloadRetryCount,
    Iterable<AsmrDownloadFolderNameField> folderNameFields =
        kDefaultAsmrDownloadFolderNameFields,
    String? customWorkFolderName,
  }) async {
    if (_disposed || _shutdownFuture != null) return;
    if (work.id <= 0) {
      throw ArgumentError.value(work.id, 'work.id');
    }
    final normalizedDestination = destinationRoot.trim();
    if (normalizedDestination.isEmpty) {
      throw ArgumentError.value(destinationRoot, 'destinationRoot');
    }
    selectedRoots = _planner.prepareDownloadTree(selectedRoots);
    if (selectedRoots.isEmpty) {
      throw ArgumentError.value(selectedRoots, 'selectedRoots');
    }
    final normalizedRetryCount = normalizeAsmrDownloadRetryCount(
      automaticFileRetryCount,
    );
    await initialize();
    if (_disposed || _shutdownFuture != null) return;

    final workId = work.workKey;
    var workFolderName =
        customWorkFolderName != null && customWorkFolderName.trim().isNotEmpty
        ? customWorkFolderName.trim()
        : buildAsmrDownloadWorkFolderName(work, folderNameFields);
    if (!PathMatcher.isContentUri(normalizedDestination)) {
      workFolderName = _planner.localRelativePath(workFolderName);
    }
    final plannedFiles = _planner.collectPlannedFiles(selectedRoots);
    final coverFile = saveCover ? _planner.plannedCoverFile(work) : null;
    if (coverFile != null &&
        !_planner.hasRemoteCoverFile(plannedFiles, coverFile)) {
      plannedFiles.add(coverFile);
    }
    _planner.validateLocalOutputs(plannedFiles, saveMetadata: saveMetadata);
    final workRootPath = _planner.joinFolderPath(
      normalizedDestination,
      workFolderName,
    );

    while (true) {
      if (_disposed || _shutdownFuture != null) return;
      final removal = _taskRemovals[workId];
      if (removal != null) {
        // Deletion can wait for an already-started replacement to finish.
        // Drain existing removals before taking the start slot.
        await removal;
        continue;
      }
      if (_startingTasks.contains(workId)) return;
      _claimAvailableOutputRoot(workId, workRootPath);
      // Releasing an old completed record can notify listeners synchronously.
      if (!_taskRemovals.containsKey(workId)) break;
    }
    _startingTasks.add(workId);
    final startingCompleter = Completer<void>();
    _startingTaskFutures[workId] = startingCompleter.future;
    try {
      final existingTask = _store[workId];
      if (existingTask != null) {
        final sameConfiguration = _planner.hasSameConfiguration(
          existingTask,
          workRootPath: workRootPath,
          conflictPolicy: conflictPolicy,
          saveMetadata: saveMetadata,
          saveCover: coverFile != null,
          automaticFileRetryCount: normalizedRetryCount,
          plannedFiles: plannedFiles,
        );
        if (sameConfiguration) {
          if (existingTask.isActive ||
              _queue.contains(workId) ||
              _activeTasks.contains(workId)) {
            return;
          }
          if (existingTask.status == AsmrDownloadTaskStatus.paused ||
              existingTask.status == AsmrDownloadTaskStatus.failed) {
            await _enqueueExistingTask(existingTask, newInstance: true);
            return;
          }
        }
        await cancelTask(workId, deleteDownloaded: false);
      }
      if (_disposed || _shutdownFuture != null) return;
      // Cancelling a previous configuration yields while its writes drain.
      _claimAvailableOutputRoot(workId, workRootPath);
      final queuedTask = _planner.createQueuedTask(
        work: work,
        selectedRoots: selectedRoots,
        plannedFiles: plannedFiles,
        destinationRoot: normalizedDestination,
        workFolderName: workFolderName,
        conflictPolicy: conflictPolicy,
        saveMetadata: saveMetadata,
        saveCover: coverFile != null,
        automaticFileRetryCount: normalizedRetryCount,
      );
      _plannedFilesMap[workId] = plannedFiles;
      _store[workId] = queuedTask;
      if (!_queue.contains(workId) && !_activeTasks.contains(workId)) {
        _queue.add(workId);
      }
      _store.notifyTaskChanged();
      await _store.flushPersistence();
      _processQueue();
    } finally {
      _startingTasks.remove(workId);
      if (identical(_startingTaskFutures[workId], startingCompleter.future)) {
        unawaited(_startingTaskFutures.remove(workId));
      }
      if (!startingCompleter.isCompleted) {
        startingCompleter.complete();
      }
    }
  }

  void _processQueue() {
    if (_disposed || _shutdownFuture != null) return;
    while (_activeTasks.length < _maxConcurrentDownloads && _queue.isNotEmpty) {
      final workId = _queue.removeAt(0);
      if (!_activeTasks.add(workId)) continue;
      unawaited(_runTask(workId));
    }
  }

  void _claimAvailableOutputRoot(String workId, String workRootPath) {
    final completedOwners = _planner.completedOwnersForOutputRoot(
      workId,
      workRootPath,
      [..._store.tasks, ..._removalsAwaitingPersistence.values],
      retainedWorkIds: {
        ..._activeTasks,
        ..._taskRemovals.keys,
        ..._startingTasks,
      },
    );
    // Release previous completed records and their deletion
    // ownership without deleting files; the new task still honors skip/overwrite.
    for (final completedId in completedOwners) {
      _removeTask(completedId);
    }
  }

  Future<void> _runTask(String workId) async {
    if (_disposed) {
      _activeTasks.remove(workId);
      return;
    }
    final initialTask = _store[workId];
    if (initialTask == null) {
      _activeTasks.remove(workId);
      _processQueue();
      return;
    }
    var taskSnapshot = initialTask;
    final manualRetryPaths = _manualRetryOnlyPaths.remove(workId);
    final isManualRetryRun = manualRetryPaths?.isNotEmpty ?? false;

    _transfers.begin(workId);

    _store[workId] = taskSnapshot.copyWith(
      status: AsmrDownloadTaskStatus.preparing,
      message: 'preparing',
    );
    _store.notifyTaskChanged();

    // Restored tasks may already include metadata in their aggregate counters.
    final metadataAccounted =
        taskSnapshot.completedFiles + taskSnapshot.skippedFiles >
        taskSnapshot.completedFilePaths.length;

    try {
      _claimAvailableOutputRoot(workId, taskSnapshot.workRootPath);
      final alreadyValidated = _plannedFilesMap.containsKey(workId);
      final plannedFiles = _plannedFilesMap.putIfAbsent(
        workId,
        () => _planner.collectTaskFiles(taskSnapshot),
      );
      if (!alreadyValidated) {
        _planner.validateLocalOutputs(
          plannedFiles,
          saveMetadata: taskSnapshot.saveMetadata,
        );
      }
      final actualFolderName = await _outputs.prepareTask(taskSnapshot);
      if (actualFolderName != taskSnapshot.workFolderName) {
        // SAF providers may shorten long names or otherwise rename on creation.
        // Persist the real name before resolving metadata or starting transfers.
        taskSnapshot = _store[workId]!.copyWith(
          workFolderName: actualFolderName,
        );
        _claimAvailableOutputRoot(workId, taskSnapshot.workRootPath);
        _store[workId] = taskSnapshot;
        _store.notifyTaskChanged();
        await flushPersistence();
      }
      _transfers.throwIfCancelled(workId);

      final workRootPath = taskSnapshot.workRootPath;
      final metadata = taskSnapshot.saveMetadata
          ? await _lookupTaskMetadata(workId, taskSnapshot.work)
          : null;
      _transfers.throwIfCancelled(workId);
      final backup = taskSnapshot.saveMetadata
          ? _planner.buildBackupDetail(
              taskSnapshot.work,
              workRootPath,
              metadata: metadata,
            )
          : null;
      final backupBytes = backup == null
          ? 0
          : _audioDetailJsonCodec.encodeNew(backup).length;

      final progress = AsmrDownloadFileProgress(
        _store[workId]!,
        keepFailures: isManualRetryRun,
        accountedMetadataBytes: metadataAccounted ? backupBytes : 0,
      );

      // Save before media becomes visible to library scans or playback.
      if (backup != null) {
        _store[workId] = _store[workId]!.copyWith(
          currentItemPath: audioDetailDocumentName,
          message: 'downloading_work_detail',
        );
        _store.notifyTaskChanged();
        final metadataCreated = await _outputs.saveTaskMetadata(
          taskSnapshot,
          backup,
        );
        final current = _store[workId]!;
        final mediaBytes = current.fileTotalBytes.values.fold<int>(
          0,
          (sum, bytes) => sum + bytes,
        );
        if (metadataCreated || !metadataAccounted) {
          final byteDelta = backupBytes - (current.totalBytes - mediaBytes);
          _store[workId] = current.copyWith(
            totalBytes: current.totalBytes + byteDelta,
          );
          if (metadataAccounted) progress.downloadedBytes += byteDelta;
        }
        if (!metadataAccounted) {
          if (metadataCreated) {
            progress.completed++;
            progress.downloadedBytes += backupBytes;
          } else {
            progress.skipped++;
          }
        }
        _store[workId] = _store[workId]!.copyWith(
          completedFiles: progress.completed,
          skippedFiles: progress.skipped,
          downloadedBytes: progress.downloadedBytes,
        );
        _store.notifyTaskChanged();
        // Persist ownership and counters before a pause or interrupted transfer.
        await flushPersistence();
        _transfers.throwIfCancelled(workId);
      }

      _store[workId] = _store[workId]!.copyWith(
        status: AsmrDownloadTaskStatus.downloading,
        completedFiles: progress.completed,
        failedFiles: progress.failed,
        downloadedBytes: progress.downloadedBytes,
        failedFilePaths: progress.failedFilePaths,
        manuallyRetryingFilePaths: progress.manuallyRetryingFilePaths,
        message: 'downloading',
      );
      _store.notifyTaskChanged();
      _store.setLiveDownloadedBytes(workId, progress.downloadedBytes);
      _store.setLiveFileDownloadedBytes(workId, progress.fileDownloadedBytes);
      final fileTotalBytes = _store[workId]!.fileTotalBytes;

      // Ensure folders
      for (final relativePath
          in fileTotalBytes.keys.map((p) => path.dirname(p)).toSet()) {
        if (relativePath == '.') continue;
        _transfers.throwIfCancelled(workId);
        await _outputs.ensureFolderPath(
          basePath: workRootPath,
          relativePath: relativePath,
          overwrite:
              taskSnapshot.conflictPolicy ==
              AsmrDownloadConflictPolicy.overwrite,
        );
      }

      if (plannedFiles.isNotEmpty) {
        await _transfers.downloadFiles(
          taskSnapshot: taskSnapshot,
          plannedFiles: plannedFiles,
          progress: progress,
        );
      }

      _transfers.throwIfCancelled(workId);
      final allPlannedFiles = _planner.collectTaskFiles(taskSnapshot);
      final succeeded = progress.failed == 0 &&
          allPlannedFiles.every(
            (file) => progress.completedFilePaths.contains(file.relativePath),
          );
      final subtitles = _subtitles;
      if (succeeded && subtitles != null) {
        await _outputs.saveDownloadSubtitles(
          _store[workId]!,
          (task) => _trackedSubtitles(task, subtitles),
          () => _transfers.throwIfCancelled(workId),
        );
        _transfers.throwIfCancelled(workId);
      }
      final finalDownloadedBytes = !succeeded
          ? progress.downloadedBytes
          : _store[workId]!.totalBytes;
      _store.setLiveDownloadedBytes(workId, finalDownloadedBytes);
      _store[workId] = _store[workId]!.copyWith(
        status: succeeded
            ? AsmrDownloadTaskStatus.completed
            : AsmrDownloadTaskStatus.failed,
        completedFiles: progress.completed,
        skippedFiles: progress.skipped,
        failedFiles: progress.failed,
        downloadedBytes: finalDownloadedBytes,
        fileProgressFractions: const <String, double>{},
        fileRetryAttempts: const <String, int>{},
        fileEntityTags: const <String, String>{},
        manuallyRetryingFilePaths: const <String>{},
        message: succeeded ? 'completed' : 'completed_with_failures',
      );
      if (succeeded) {
        _trimCompletedHistory();
      }
      _store.notifyTaskChanged();
      final completedTask = succeeded ? _store[workId] : null;
      await flushPersistence();
      if (!_disposed &&
          _shutdownFuture == null &&
          completedTask != null &&
          !_transfers.isCancelled(workId)) {
        _completedTasksController.add(completedTask);
      }
    } on DownloadCancelled {
      final currentTask = _store[workId];
      if (!_disposed && currentTask != null) {
        final paused = _transfers.isPaused(workId);
        _store[workId] = currentTask.copyWith(
          status: paused
              ? AsmrDownloadTaskStatus.paused
              : AsmrDownloadTaskStatus.failed,
          fileRetryAttempts: const <String, int>{},
          manuallyRetryingFilePaths: const <String>{},
          message: paused ? 'paused' : 'cancelled',
        );
        _store.notifyTaskChanged();
      }
    } catch (error, stackTrace) {
      final currentTask = _store[workId];
      if (!_disposed) {
        AppLogService.error(
          'asmr_download_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!_disposed && currentTask != null) {
        _store[workId] = currentTask.copyWith(
          status: AsmrDownloadTaskStatus.failed,
          fileRetryAttempts: const <String, int>{},
          manuallyRetryingFilePaths: const <String>{},
          error: error.toString(),
          message: 'failed',
        );
        _store.notifyTaskChanged();
      }
    } finally {
      _manualRetryOnlyPaths.remove(workId);
      _plannedFilesMap.remove(workId);
      _transfers.finish(workId);
      _activeTasks.remove(workId);

      _store.removeLiveProgress(workId);
      if (!_disposed && _shutdownFuture == null) {
        AppCacheService.scheduleEnforce();
        _processQueue();
      }
    }
  }

  Future<void> flushPersistence() {
    if (_initialized || _disposed) return _store.flushPersistence();
    return initialize().then((_) => _store.flushPersistence());
  }

  Future<void> shutdown() => _shutdownFuture ??= _shutdownOnce();

  Future<void> _shutdownOnce() async {
    if (_disposed) return;
    try {
      await initialize();
    } catch (error, stackTrace) {
      // The store remains unable to persist until the complete record restores.
      AppLogService.warning(
        'asmr_download_shutdown_restore_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
    final runningWorkIds = <String>{..._queue, ..._activeTasks};
    final activeCompletions = _transfers.pendingTasks;
    final pendingRemovals = Future.wait<void>(_taskRemovals.values);
    _queue.clear();
    _manualRetryOnlyPaths.clear();
    _transfers.shutdown();
    try {
      try {
        await Future.wait<void>([activeCompletions, pendingRemovals]);
      } finally {
        // Removal may be awaiting native deletion or persistence after its
        // transfer has finished. Its final state must reach the store first.
        await _store.shutdown(pauseWorkIds: runningWorkIds);
      }
    } finally {
      _disposed = true;
      unawaited(_completedTasksController.close());
    }
  }

  void dispose() => unawaited(shutdown());

  Future<DlsiteMetadata?> _lookupTaskMetadata(
    String workId,
    AsmrWork work,
  ) async {
    final lookup = _metadataLookup;
    if (lookup == null || work.rjCode.isEmpty) return null;
    final dlsiteCancellation = DlsiteRequestCancellation();
    try {
      return await _transfers.waitForExternal(
        workId,
        () => DlsiteRequestCancellation.runScoped(
          dlsiteCancellation,
          () => lookup(work.rjCode),
        ),
        onCancel: dlsiteCancellation.cancel,
      );
    } on DownloadCancelled {
      rethrow;
    } catch (error, stackTrace) {
      AppLogService.warning(
        'asmr_download_metadata_lookup_failed rj=${work.rjCode}',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    } finally {
      dlsiteCancellation.cancel();
    }
  }

  bool _canScheduleTask(String workId) =>
      !_disposed &&
      _shutdownFuture == null &&
      !_startingTasks.contains(workId) &&
      !_taskRemovals.containsKey(workId);

  Future<void> resumeTask(String workId, {Object? expectedInstanceId}) async {
    if (!_canScheduleTask(workId)) return;
    await initialize();
    while (_canScheduleTask(workId)) {
      final task = _store[workId];
      if (task == null ||
          (expectedInstanceId != null &&
              task.instanceId != expectedInstanceId) ||
          (task.status != AsmrDownloadTaskStatus.paused &&
              task.status != AsmrDownloadTaskStatus.failed)) {
        return;
      }
      if (_activeTasks.contains(workId)) {
        // A failed transfer can publish its final status before its last write.
        await _transfers.waitFor(workId);
        continue;
      }
      await _enqueueExistingTask(task);
      return;
    }
  }

  Future<bool> retryFailedFile(String workId, String relativePath) async {
    if (!_canScheduleTask(workId)) return false;
    await initialize();
    if (!_canScheduleTask(workId)) return false;
    _store.flushFileOutcomes(workId);
    final task = _store[workId];
    final normalizedPath = relativePath.trim();
    if (task == null ||
        normalizedPath.isEmpty ||
        !task.failedFilePaths.contains(normalizedPath) ||
        task.manuallyRetryingFilePaths.contains(normalizedPath)) {
      return false;
    }
    final plannedFile = _planner.findPlannedFile(task, normalizedPath);
    if (plannedFile == null) return false;

    final canRetryActiveTask = _transfers.canRetry(workId);
    final canStartFailedTask =
        task.status == AsmrDownloadTaskStatus.failed &&
        !_activeTasks.contains(workId) &&
        !_queue.contains(workId);
    if (!canRetryActiveTask && !canStartFailedTask) return false;

    final retryAttempts = Map<String, int>.from(task.fileRetryAttempts)
      ..remove(normalizedPath);
    final retryingPaths = Set<String>.from(task.manuallyRetryingFilePaths)
      ..add(normalizedPath);
    final retryingTask = task.copyWith(
      fileRetryAttempts: retryAttempts,
      manuallyRetryingFilePaths: retryingPaths,
    );
    _store[workId] = retryingTask;
    _store.notifyTaskChanged(changedWorkIds: <String>{workId});

    if (canRetryActiveTask) {
      _transfers.retry(workId, plannedFile);
    } else {
      _manualRetryOnlyPaths[workId] = <String>{normalizedPath};
      _plannedFilesMap[workId] = <PlannedDownloadFile>[plannedFile];
      await _enqueueExistingTask(retryingTask);
    }
    return true;
  }

  Future<void> _enqueueExistingTask(
    AsmrDownloadTaskSnapshot task, {
    bool newInstance = false,
  }) async {
    final workId = task.work.workKey;

    _store[workId] = task.copyWith(
      newInstance: newInstance,
      status: AsmrDownloadTaskStatus.idle,
      message: 'queued',
    );
    if (!_queue.contains(workId)) _queue.add(workId);
    _store.notifyTaskChanged();
    await _store.flushPersistence();
    _processQueue();
  }

  Future<bool> _restorePersistedTasksFromPreferences() async {
    try {
      final restored = await _store.restorePersistedTasks(
        reader: _persistenceReader,
        isDisposed: () => _disposed,
      );
      if (_disposed) return restored.fromFile;
      for (final snapshot in restored.tasks) {
        final workKey = snapshot.task.work.workKey;
        final workRoot = snapshot.task.workRootPath;
        Set<String>? allowedStaging;
        Future<Set<String>> ensureAllowedStaging() async =>
            allowedStaging ??= await _outputs.allowedPersistentStagingPaths(
              snapshot.task,
              _planner.collectTaskFiles(snapshot.task),
            );
        final ownedPaths = <String>{};
        for (final value in snapshot.createdOutputPaths) {
          if (AsmrDownloadOutputStore.isPathWithinTaskScope(
            value,
            workRootPath: workRoot,
          )) {
            ownedPaths.add(value);
          } else if (value.trim().endsWith('.doujin.part') &&
              AsmrDownloadOutputStore.isPathWithinTaskScope(
                value,
                workRootPath: workRoot,
                allowedStagingPaths: await ensureAllowedStaging(),
              )) {
            ownedPaths.add(value);
          }
        }
        if (_disposed) return restored.fromFile;
        final ownedJson = <String, CreatedDownloadJsonDocument>{
          for (final entry in snapshot.createdJsonDocuments.entries)
            if (AsmrDownloadOutputStore.isPathWithinTaskScope(
                  entry.key,
                  workRootPath: workRoot,
                ) &&
                AsmrDownloadOutputStore.isPathWithinTaskScope(
                  entry.value.location.basePath,
                  workRootPath: workRoot,
                ))
              entry.key: entry.value,
        };
        _store.restoreTask(snapshot.task);
        _outputs.fingerprints[workKey] = {
          for (final entry in snapshot.outputFingerprints.entries)
            if (AsmrDownloadOutputStore.isPathWithinTaskScope(
              entry.key,
              workRootPath: workRoot,
            ))
              entry.key: entry.value,
        };
        _outputs.createdOutputPaths[workKey] = ownedPaths;
        _outputs.createdJsonDocuments[workKey] = ownedJson;
      }
      return restored.fromFile;
    } catch (error, stackTrace) {
      AppLogService.warning(
        'asmr_download_restore_failed',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  void _trimCompletedHistory() {
    final obsoleteWorkIds = _store.trimCompletedHistory(
      retainedWorkIds: {
        ..._activeTasks,
        ..._taskRemovals.keys,
        ..._startingTasks,
      },
    );
    for (final obsoleteWorkId in obsoleteWorkIds) {
      _outputs.forgetTask(obsoleteWorkId);
    }
  }
}

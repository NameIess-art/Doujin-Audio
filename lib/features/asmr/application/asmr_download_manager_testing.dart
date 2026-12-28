part of 'asmr_download_manager.dart';

@visibleForTesting
extension AsmrDownloadManagerTesting on AsmrDownloadManager {
  void debugSetCurrentTaskForTesting(
    AsmrDownloadTaskSnapshot? task, {
    bool progressOnly = false,
    bool queued = false,
  }) {
    if (task != null) {
      _store[task.work.workKey] = task;
      if (queued && !_queue.contains(task.work.workKey)) {
        _queue.add(task.work.workKey);
      }
      if (task.status == AsmrDownloadTaskStatus.completed) {
        _retainOnlyLatestCompletedTask(task.work.workKey);
      }
    }
    if (progressOnly && task != null) {
      _store.notifyProgressChanged(task.work.workKey);
    } else {
      _store.notifyTaskChanged(
        changedWorkIds:
            task == null || task.status == AsmrDownloadTaskStatus.completed
            ? null
            : {task.work.workKey},
      );
    }
  }

  void debugRecordDownloadChunkForTesting(
    String workId,
    String relativePath,
    int chunkLength,
    int fileDownloadedBytes,
  ) {
    _store.recordDownloadChunk(
      workId,
      relativePath,
      chunkLength,
      fileDownloadedBytes,
    );
  }

  void debugRecordCreatedOutputPathForTesting(
    String workId,
    String outputPath,
  ) {
    _outputs.createdOutputPaths
        .putIfAbsent(workId, () => <String>{})
        .add(outputPath);
  }

  void debugRemoveTaskForTesting(String workId) {
    _store.remove(workId);
    _queue.remove(workId);
    _manualRetryOnlyPaths.remove(workId);
    _plannedFilesMap.remove(workId);
    _store.notifyTaskChanged(changedWorkIds: <String>{workId});
  }

  void debugFlushProgressNotificationsForTesting() {
    _store.flushPendingProgressNotifications();
  }

  Future<void> debugRunStructuralPersistenceForTesting() async {
    await initialize();
    // ignore: invalid_use_of_visible_for_testing_member
    await _store.runStructuralPersistenceForTesting();
  }

  Future<void> debugRunProgressCheckpointForTesting() async {
    await initialize();
    // ignore: invalid_use_of_visible_for_testing_member
    await _store.runProgressCheckpointForTesting();
  }
}

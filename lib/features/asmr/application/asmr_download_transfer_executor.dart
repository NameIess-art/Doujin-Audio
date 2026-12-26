import 'dart:async';
import 'dart:collection';
import 'dart:io';

import '../domain/asmr_download.dart';
import 'asmr_download_models.dart';
import 'asmr_download_internal_models.dart';
import 'asmr_download_task_store.dart';
import 'asmr_download_transfer_service.dart';
import 'asmr_download_cleanup.dart';
import 'asmr_request_cancellation.dart';

/// Owns active transfers and their interruption/waiting lifetime.
class AsmrDownloadTransferExecutor {
  AsmrDownloadTransferExecutor({
    required AsmrDownloadTaskStore store,
    required AsmrDownloadOutputStore outputs,
    required Duration automaticFileRetryDelay,
  }) : _store = store,
       _outputs = outputs {
    _service = AsmrDownloadTransferService(
      store: store,
      outputs: outputs,
      automaticFileRetryDelay: automaticFileRetryDelay,
      isDisposed: () => _disposed,
      isPaused: isPaused,
      throwIfCancelled: throwIfCancelled,
      cancellationTokenFor: _cancellationTokenFor,
    );
  }
  static const int _maxConcurrentFilesPerTask = 3;
  final AsmrDownloadTaskStore _store;
  final AsmrDownloadOutputStore _outputs;
  late final AsmrDownloadTransferService _service;
  final Map<String, HttpClient> _activeHttpClients = {};
  final Map<String, void Function(PlannedDownloadFile)>
  _activeFileRetryDispatchers = {};
  final Map<String, Completer<void>> _completions = {};
  final Map<String, AsmrRequestCancellationToken> _cancellationTokens = {};
  final Set<String> _cancelled = {};
  final Set<String> _paused = {};
  final Set<String> _stopped = {};
  bool _disposed = false;

  void begin(String workId) {
    _completions[workId] = Completer<void>();
    _cancelled.remove(workId);
    _stopped.remove(workId);
    _cancellationTokens.remove(workId)?.cancel();
    _cancellationTokens[workId] = AsmrRequestCancellationToken();
  }

  AsmrRequestCancellationToken _cancellationTokenFor(String workId) {
    final existing = _cancellationTokens[workId];
    if (existing != null) return existing;
    final token = AsmrRequestCancellationToken();
    if (_disposed ||
        isCancelled(workId) ||
        isPaused(workId) ||
        _stopped.contains(workId)) {
      token.cancel();
    } else {
      _cancellationTokens[workId] = token;
    }
    return token;
  }

  bool isCancelled(String workId) => _cancelled.contains(workId);
  bool isPaused(String workId) => _paused.contains(workId);
  void throwIfCancelled(String workId) {
    if (_disposed ||
        isCancelled(workId) ||
        isPaused(workId) ||
        _stopped.contains(workId)) {
      throw const DownloadCancelled();
    }
  }

  Future<T> waitForExternal<T>(
    String workId,
    Future<T> Function() operation, {
    void Function()? onCancel,
  }) async {
    throwIfCancelled(workId);
    final token = _cancellationTokenFor(workId);
    final interrupted = Completer<T>();
    // Shared clients outlive this task; interrupt its wait without closing them.
    final removeListener = token.addListener(() {
      onCancel?.call();
      if (!interrupted.isCompleted) {
        interrupted.completeError(const DownloadCancelled());
      }
    });
    final pending = operation();
    unawaited(pending.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    try {
      final result = await Future.any<T>([pending, interrupted.future]);
      throwIfCancelled(workId);
      return result;
    } finally {
      removeListener();
    }
  }

  void pause(String workId) {
    if (isCancelled(workId)) return;
    _paused.add(workId);
    _cancellationTokens[workId]?.cancel();
    _activeHttpClients[workId]?.close(force: true);
  }

  void cancel(String workId) {
    _paused.remove(workId);
    _cancelled.add(workId);
    _cancellationTokens[workId]?.cancel();
    _activeHttpClients[workId]?.close(force: true);
  }

  Future<void> waitFor(String workId) =>
      _completions[workId]?.future ?? Future<void>.value();
  Future<void> get pendingTasks =>
      Future.wait<void>(_completions.values.map((value) => value.future));
  bool canRetry(String workId) =>
      _activeFileRetryDispatchers.containsKey(workId);
  void retry(String workId, PlannedDownloadFile item) =>
      _activeFileRetryDispatchers[workId]!(item);
  void finish(String workId) {
    _activeFileRetryDispatchers.remove(workId);
    _cancelled.remove(workId);
    _paused.remove(workId);
    _stopped.remove(workId);
    _cancellationTokens.remove(workId);
    final completion = _completions.remove(workId);
    if (completion != null && !completion.isCompleted) completion.complete();
  }

  void shutdown() {
    _disposed = true;
    _activeFileRetryDispatchers.clear();
    // Exit preserves resumable work; an earlier cancel must still clean output.
    _paused.addAll(_completions.keys.where((workId) => !isCancelled(workId)));
    for (final token in _cancellationTokens.values) {
      token.cancel();
    }
    for (final client in _activeHttpClients.values) {
      client.close(force: true);
    }
    _activeHttpClients.clear();
  }

  Future<void> downloadFiles({
    required AsmrDownloadTaskSnapshot taskSnapshot,
    required List<PlannedDownloadFile> plannedFiles,
    required AsmrDownloadFileProgress progress,
  }) async {
    final workId = taskSnapshot.work.workKey;
    final workRootPath = taskSnapshot.workRootPath;
    final conflictPolicy = taskSnapshot.conflictPolicy;

    final client = HttpClient()
      ..autoUncompress = false
      ..maxConnectionsPerHost = _maxConcurrentFilesPerTask
      ..connectionTimeout = const Duration(seconds: 15);
    _activeHttpClients[workId] = client;
    try {
      final pendingFiles = ListQueue<PlannedDownloadFile>();
      final completedCandidates = <PlannedDownloadFile>[
        for (final item in plannedFiles)
          if (progress.completedFilePaths.contains(item.relativePath)) item,
      ];
      final existingCompleted = <String>{};
      if (completedCandidates.isNotEmpty) {
        const probeConcurrency = 6;
        for (var start = 0; start < completedCandidates.length; start += probeConcurrency) {
          throwIfCancelled(workId);
          final batch = completedCandidates.sublist(
            start,
            start + probeConcurrency > completedCandidates.length
                ? completedCandidates.length
                : start + probeConcurrency,
          );
          final results = await Future.wait(
            batch.map(
              (item) => _outputs.targetFileExists(
                workRootPath,
                item,
                coverOutputPath: taskSnapshot.coverOutputPath,
                actualOutputPath:
                    taskSnapshot.actualOutputPaths[item.relativePath],
              ),
            ),
          );
          for (var i = 0; i < batch.length; i++) {
            if (results[i]) {
              existingCompleted.add(batch[i].relativePath);
            }
          }
        }
      }
      for (final item in plannedFiles) {
        if (progress.completedFilePaths.contains(item.relativePath)) {
          if (existingCompleted.contains(item.relativePath)) {
            continue;
          }
          _store.reconcileLiveFileProgress(workId, item.relativePath, 0);
          progress.downloadedBytes =
              _store.liveDownloadedBytes(workId) ?? progress.downloadedBytes;
          progress.completedFilePaths.remove(item.relativePath);
          progress.fileDownloadedBytes.remove(item.relativePath);
          _store.setLiveFileProgress(workId, item.relativePath, null);
          if (progress.skippedFilePaths.remove(item.relativePath)) {
            if (progress.skipped > 0) progress.skipped--;
          } else if (progress.completed > 0) {
            progress.completed--;
          } else if (progress.skipped > 0) {
            progress.skipped--;
          }
        }
        pendingFiles.add(item);
      }
      final activeTransfers = <Future<void>>{};
      final transfersDone = Completer<void>();
      var transfersStopped = false;
      Object? firstError;
      StackTrace? firstErrorStack;

      Future<void> downloadOneFile(PlannedDownloadFile item) async {
        throwIfCancelled(workId);
        final previousFileBytes =
            progress.fileDownloadedBytes[item.relativePath] ?? 0;
        final wasAlreadyAccounted = progress.completedFilePaths.contains(
          item.relativePath,
        );
        final wasFailed = progress.failedFilePaths.contains(item.relativePath);
        final wasManualRetry = progress.manuallyRetryingFilePaths.contains(
          item.relativePath,
        );
        _store[workId] = _store[workId]!.copyWith(
          currentItemPath: item.relativePath,
          message: item.relativePath,
        );
        _store.notifyProgressChanged(workId);

        final result = await _service.downloadItem(
          item,
          workId: workId,
          task: taskSnapshot,
          workRootPath: workRootPath,
          conflictPolicy: wasAlreadyAccounted
              ? AsmrDownloadConflictPolicy.skip
              : conflictPolicy,
          client: client,
        );

        if (result.saved || result.skipped) {
          if (!wasAlreadyAccounted) {
            if (result.saved) {
              progress.completed++;
              progress.skippedFilePaths.remove(item.relativePath);
            } else {
              progress.skipped++;
              progress.skippedFilePaths.add(item.relativePath);
            }
          }
          progress.completedFilePaths.add(item.relativePath);
          if (wasFailed && progress.failedFilePaths.remove(item.relativePath)) {
            if (progress.failed > 0) progress.failed--;
          }
        } else if (!wasFailed &&
            progress.failedFilePaths.add(item.relativePath)) {
          progress.failed++;
        }
        if (wasManualRetry) {
          progress.manuallyRetryingFilePaths.remove(item.relativePath);
        }

        // Chunks are accounted for eagerly in the task store. Apply only
        // the difference not already represented by the live counter.
        final liveFileProgress = _store.liveFileDownloadedBytes(
          workId,
          fallback: progress.fileDownloadedBytes,
        );
        final liveFileBytes =
            liveFileProgress[item.relativePath] ?? previousFileBytes;
        final unaccountedBytes = result.bytesDownloaded - liveFileBytes;
        if (unaccountedBytes != 0) {
          final liveBytes =
              _store.liveDownloadedBytes(workId) ?? progress.downloadedBytes;
          _store.setLiveDownloadedBytes(workId, liveBytes + unaccountedBytes);
        }
        progress.downloadedBytes =
            _store.liveDownloadedBytes(workId) ?? progress.downloadedBytes;
        _store.setLiveFileProgress(
          workId,
          item.relativePath,
          result.bytesDownloaded,
        );
        progress.fileDownloadedBytes[item.relativePath] =
            result.bytesDownloaded;

        _store.recordFileOutcome(workId, progress);
      }

      late void Function() pumpTransfers;
      void enqueueManualRetry(PlannedDownloadFile item) {
        if (transfersStopped || transfersDone.isCompleted) return;
        progress.manuallyRetryingFilePaths.add(item.relativePath);
        pendingFiles.add(item);
        pumpTransfers();
      }

      pumpTransfers = () {
        while (!transfersStopped &&
            pendingFiles.isNotEmpty &&
            activeTransfers.length < _maxConcurrentFilesPerTask) {
          final item = pendingFiles.removeFirst();
          late final Future<void> transfer;
          transfer = downloadOneFile(item);
          activeTransfers.add(transfer);
          unawaited(
            transfer.then<void>(
              (_) {
                activeTransfers.remove(transfer);
                pumpTransfers();
              },
              onError: (Object error, StackTrace stackTrace) {
                activeTransfers.remove(transfer);
                if (!transfersStopped) {
                  firstError = error;
                  firstErrorStack = stackTrace;
                  transfersStopped = true;
                  _stopped.add(workId);
                  _cancellationTokens[workId]?.cancel();
                  pendingFiles.clear();
                  client.close(force: true);
                }
                pumpTransfers();
              },
            ),
          );
        }
        if (pendingFiles.isEmpty &&
            activeTransfers.isEmpty &&
            !transfersDone.isCompleted) {
          if (firstError case final error?) {
            transfersDone.completeError(error, firstErrorStack);
          } else {
            transfersDone.complete();
          }
        }
      };

      _activeFileRetryDispatchers[workId] = enqueueManualRetry;
      pumpTransfers();
      await transfersDone.future;
    } finally {
      _store.flushFileOutcomes(workId);
      _stopped.remove(workId);
      _activeFileRetryDispatchers.remove(workId);
      if (identical(_activeHttpClients[workId], client)) {
        _activeHttpClients.remove(workId);
      }
      client.close(force: true);
    }
  }
}

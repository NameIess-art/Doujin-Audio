import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as path;

import '../domain/asmr_download.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/persistence/json_document_store.dart';
import '../../../core/media/audio_detail_json_codec.dart';
import '../../../core/media/cover_image_format.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/remote_media_file.dart';
import '../../../core/logging/app_log_service.dart';
import 'asmr_download_models.dart';
import 'asmr_download_internal_models.dart';
import 'asmr_download_cleanup.dart';
import 'asmr_download_planner.dart';
import 'asmr_download_task_store.dart';
import 'asmr_download_io.dart';
import 'asmr_download_media_transfer.dart';
import 'asmr_request_cancellation.dart';

final class _MissingLanCover implements Exception {
  const _MissingLanCover();
}

enum _CommitOutcome { committed, skipped, failed }

class AsmrDownloadTransferService {
  AsmrDownloadTransferService({
    required AsmrDownloadTaskStore store,
    required AsmrDownloadOutputStore outputs,
    required Duration automaticFileRetryDelay,
    required this.isDisposed,
    required this.isPaused,
    required this.throwIfCancelled,
    AsmrRequestCancellationToken? Function(String workId)? cancellationTokenFor,
    AsmrHlsAudioTransfer? hlsAudioTransfer,
  }) : _store = store,
       _outputs = outputs,
       _cancellationTokenFor = cancellationTokenFor,
       _hlsAudioTransfer = hlsAudioTransfer ?? AsmrHlsAudioTransfer(),
       _automaticFileRetryDelay = automaticFileRetryDelay;
  final AsmrDownloadTaskStore _store;
  final AsmrDownloadOutputStore _outputs;
  final AsmrRequestCancellationToken? Function(String workId)?
  _cancellationTokenFor;
  final AsmrHlsAudioTransfer _hlsAudioTransfer;
  final Duration _automaticFileRetryDelay;
  final bool Function() isDisposed;
  final bool Function(String) isPaused;
  final void Function(String) throwIfCancelled;
  static const _planner = AsmrDownloadPlanner();
  static const int _etagSidecarMinBytes = 1024 * 1024;
  static const Set<String> _smallNonResumableExtensions = <String>{
    '.lrc',
    '.vtt',
    '.srt',
    '.ass',
    '.ssa',
    '.txt',
    '.md',
    '.json',
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.bmp',
  };

  static File _entityTagSidecarFile(File stagingFile) => localDownloadFile(
    '${stripWindowsExtendedLocalPath(stagingFile.path)}.etag',
  );
  Future<DownloadWriteResult> downloadItem(
    PlannedDownloadFile item, {
    required String workId,
    required AsmrDownloadTaskSnapshot task,
    required String workRootPath,
    required AsmrDownloadConflictPolicy conflictPolicy,
    required HttpClient client,
  }) async {
    final reference = item.mediaReference;
    if (reference?.isHls == true &&
        (reference!.downloadUrl == null ||
            _store[workId]?.actualOutputPaths.containsKey(item.relativePath) ==
                true)) {
      return _downloadHlsItem(
        item,
        workId: workId,
        task: task,
        conflictPolicy: conflictPolicy,
      );
    }
    try {
      return await _downloadItem(
        item,
        workId: workId,
        task: task,
        workRootPath: workRootPath,
        conflictPolicy: conflictPolicy,
        client: client,
      );
    } on _MissingLanCover {
      return const DownloadWriteResult.skipped(bytesDownloaded: 0);
    } on AsmrOriginalUnavailable {
      if (reference?.isHls != true) rethrow;
    }
    throwIfCancelled(workId);
    return _downloadHlsItem(
      item,
      workId: workId,
      task: task,
      conflictPolicy: conflictPolicy,
    );
  }

  Future<File> _prepareStagingFile({
    required String workId,
    required String workRootPath,
    required String relativePath,
    String? localTargetPath,
    bool forcePersistent = false,
  }) async {
    final stagingFile = forcePersistent || PathMatcher.isContentUri(workRootPath)
        ? await _outputs.persistentStagingFile(workRootPath, relativePath)
        : localDownloadFile(
            '${localTargetPath ?? _planner.resolveLocalPathWithin(workRootPath, relativePath)}.doujin.part',
          );
    if (!await stagingFile.exists()) {
      _outputs.createdOutputPaths[workId]?.add(
        stripWindowsExtendedLocalPath(stagingFile.path),
      );
    }
    return stagingFile;
  }

  // A first-time skip respects existing user files regardless of remote size.
  // On resume, a previously saved output must still satisfy its byte contract.
  Future<DownloadOutputInfo?> _inspectSkipTarget(
    AsmrDownloadTaskSnapshot task,
    PlannedDownloadFile item,
    String target,
  ) {
    final saved =
        task.completedFilePaths.contains(item.relativePath) &&
        !task.skippedFilePaths.contains(item.relativePath);
    return _outputs.inspectOutput(
      target,
      item.relativePath,
      task: saved ? task : null,
      plannedSize: saved ? item.size : 0,
    );
  }

  Future<_CommitOutcome> _commitStagedOutput({
    required AsmrDownloadTaskSnapshot task,
    required PlannedDownloadFile item,
    required File staging,
    required String workRootPath,
    required String relativePath,
    required String targetPath,
    required AsmrDownloadConflictPolicy conflictPolicy,
  }) async {
    final id = task.work.workKey;
    final fingerprint = await AsmrDownloadOutputStore.fingerprintFile(staging);
    throwIfCancelled(id);
    final skip = conflictPolicy == AsmrDownloadConflictPolicy.skip;
    final prior = skip
        ? await _inspectSkipTarget(task, item, targetPath)
        : null;
    if (prior?.valid == true) return _CommitOutcome.skipped;
    final exists = skip
        ? prior != null
        : await _outputs.outputPathExists(targetPath);
    final empty = prior?.length == 0;
    var replaceTruncatedUnderSkip = false;
    if (skip && exists && !empty) {
      // Under skip policy, only replace a nonempty existing destination when
      // its content is verified to be a truncated prefix of the newly
      // downloaded staging file; preserve user-replaced files of any size.
      replaceTruncatedUnderSkip = await _outputs.isTruncatedPrefixOfFile(
        targetPath,
        staging,
        prior!.length,
      );
      if (!replaceTruncatedUnderSkip) {
        return _CommitOutcome.skipped;
      }
    }
    throwIfCancelled(id);
    if (PathMatcher.isContentUri(workRootPath)) {
      final copied = await _outputs.gateway.copyFileToFolder(
        sourcePath: staging.path,
        folder: workRootPath,
        relativePath: relativePath,
        overwrite: !skip || empty || replaceTruncatedUnderSkip,
      );
      if (!copied) return _CommitOutcome.failed;
    } else {
      final targetFile = localDownloadFile(targetPath);
      await targetFile.parent.create(recursive: true);
      final committed = await commitLocalDownloadedFile(
        staging: staging,
        target: targetFile,
        conflictPolicy: replaceTruncatedUnderSkip
            ? AsmrDownloadConflictPolicy.overwrite
            : conflictPolicy,
      );
      if (!committed) return _CommitOutcome.skipped;
    }
    _outputs.recordCommit(
      id,
      targetPath,
      fingerprint,
      created: !exists || empty || replaceTruncatedUnderSkip,
    );
    return _CommitOutcome.committed;
  }

  static Future<void> _rejectAudioErrorPage(File file) async {
    final handle = await file.open();
    try {
      final bytes = await handle.read(64);
      if (bytes.isEmpty) {
        throw const FormatException('Downloaded audio file is empty.');
      }
      final prefix = utf8
          .decode(bytes, allowMalformed: true)
          .trimLeft()
          .toLowerCase();
      if (prefix.startsWith('<!doctype html') ||
          prefix.startsWith('<html') ||
          prefix.startsWith('<?xml') ||
          prefix.startsWith('<head') ||
          prefix.startsWith('<body') ||
          prefix.startsWith('{"error"') ||
          prefix.startsWith('{"message"')) {
        throw const FormatException(
          'Downloaded audio response appears to be an error document.',
        );
      }
    } finally {
      await handle.close();
    }
  }

  Future<void> _cleanupTempResult(
    _TemporaryDownloadResult tempResult, {
    required String workId,
    required String relativePath,
  }) async {
    try {
      if (!isPaused(workId) && !isDisposed()) {
        await _outputs.deleteFileIfPresent(
          _entityTagSidecarFile(tempResult.file),
        );
        if (await tempResult.file.exists()) {
          await tempResult.file.delete();
        }
        _setFileEntityTag(workId, relativePath, null);
      }
    } catch (_) {
      // Temporary download cleanup is best effort after the primary result.
    }
    tempResult.cacheLease.release();
  }

  Future<DownloadWriteResult> _downloadHlsItem(
    PlannedDownloadFile item, {
    required String workId,
    required AsmrDownloadTaskSnapshot task,
    required AsmrDownloadConflictPolicy conflictPolicy,
  }) async {
    throwIfCancelled(workId);
    final relativePath = _planner.hlsOutputPath(item.relativePath);
    final targetPath = _planner.joinFolderPath(task.workRootPath, relativePath);
    final current = _store[workId]!;
    final hadActualOutputBefore =
        current.actualOutputPaths[item.relativePath] == relativePath;
    if (!hadActualOutputBefore) {
      _store[workId] = current.copyWith(
        actualOutputPaths: {
          ...current.actualOutputPaths,
          item.relativePath: relativePath,
        },
      );
      _store.notifyTaskChanged(changedWorkIds: {workId});
    }
    throwIfCancelled(workId);
    if (conflictPolicy == AsmrDownloadConflictPolicy.skip &&
        (await _inspectSkipTarget(task, item, targetPath))?.valid == true) {
      return DownloadWriteResult.skipped(
        bytesDownloaded:
            current.fileTotalBytes[item.relativePath] ??
            current.fileDownloadedBytes[item.relativePath] ??
            item.size,
      );
    }
    final starting = _store[workId]!;
    _store[workId] = starting.copyWith(
      totalBytes:
          starting.totalBytes -
          (starting.fileTotalBytes[item.relativePath] ?? item.size),
      fileTotalBytes: {...starting.fileTotalBytes, item.relativePath: 0},
    );
    _store.notifyProgressChanged(workId);
    final staging = PathMatcher.isContentUri(task.workRootPath)
        ? await _outputs.persistentStagingFile(task.workRootPath, relativePath)
        : localDownloadFile('$targetPath.doujin.part');
    final logicalStagingPath = stripWindowsExtendedLocalPath(staging.path);
    final lease = AppCacheService.protectPaths([logicalStagingPath]);
    _outputs.createdOutputPaths[workId]?.add(logicalStagingPath);
    var committedHls = false;
    try {
      for (var attempt = 0; ; attempt++) {
        throwIfCancelled(workId);
        _store.reconcileLiveFileProgress(workId, item.relativePath, 0);
        final restarting = _store[workId]!;
        _store[workId] = restarting.copyWith(
          fileProgressFractions: {
            ...restarting.fileProgressFractions,
            item.relativePath: 0,
          },
        );
        _store.notifyProgressChanged(workId);
        var lastOutputBytes = 0;
        var lastReportedFraction = -1.0;
        var lastReportAtMs = 0;
        try {
          await _hlsAudioTransfer.save(
            reference: item.mediaReference!,
            output: staging,
            cancellationToken: _cancellationTokenFor?.call(workId),
            onBytes: (bytes) {
              _store.recordReceivedBytes(workId, bytes - lastOutputBytes);
              lastOutputBytes = bytes;
              _store.reconcileLiveFileProgress(
                workId,
                item.relativePath,
                bytes,
              );
            },
            onProgress: (fraction) {
              final clamped = fraction.clamp(0.0, 1.0);
              final nowMs = DateTime.now().millisecondsSinceEpoch;
              if (clamped < 1.0 &&
                  lastReportedFraction >= 0 &&
                  nowMs - lastReportAtMs < 120 &&
                  (clamped - lastReportedFraction).abs() < 0.01) {
                return;
              }
              lastReportedFraction = clamped;
              lastReportAtMs = nowMs;
              final latest = _store[workId];
              if (latest == null) return;
              _store[workId] = latest.copyWith(
                fileProgressFractions: {
                  ...latest.fileProgressFractions,
                  item.relativePath: clamped,
                },
              );
              _store.notifyProgressChanged(workId);
            },
            isCancelled: () {
              try {
                throwIfCancelled(workId);
                return false;
              } on DownloadCancelled {
                return true;
              }
            },
          );
          _store.flushPendingProgressNotifications();
          break;
        } on DownloadCancelled {
          rethrow;
        } catch (error, stackTrace) {
          throwIfCancelled(workId);
          if (attempt >= current.automaticFileRetryCount) {
            AppLogService.error(
              'asmr_download_hls_failed path=${item.relativePath}',
              error: error,
              stackTrace: stackTrace,
            );
            return const DownloadWriteResult.failure(bytesDownloaded: 0);
          }
          await _waitForFileRetry(workId, item.relativePath, attempt + 1);
        }
      }
      throwIfCancelled(workId);
      if (!_store.isFileOutputPathDurable(
        workId,
        item.relativePath,
        relativePath,
      )) {
        await _store.flushPersistence();
      }
      throwIfCancelled(workId);
      final length = await staging.length();
      final outcome = await _commitStagedOutput(
        task: task,
        item: item,
        staging: staging,
        workRootPath: task.workRootPath,
        relativePath: relativePath,
        targetPath: targetPath,
        conflictPolicy: conflictPolicy,
      );
      if (outcome == _CommitOutcome.skipped) {
        committedHls = true;
        return DownloadWriteResult.skipped(bytesDownloaded: length);
      }
      if (outcome != _CommitOutcome.committed) {
        return const DownloadWriteResult.failure(bytesDownloaded: 0);
      }
      committedHls = true;
      final finished = _store[workId]!;
      final previousSize =
          finished.fileTotalBytes[item.relativePath] ?? item.size;
      _store[workId] = finished.copyWith(
        totalBytes: finished.totalBytes - previousSize + length,
        fileTotalBytes: {...finished.fileTotalBytes, item.relativePath: length},
      );
      return DownloadWriteResult.success(bytesDownloaded: length);
    } finally {
      // Failed/paused HLS output is discarded and cannot contribute saved bytes.
      if (_store[workId]?.fileTotalBytes[item.relativePath] == 0) {
        _store.reconcileLiveFileProgress(workId, item.relativePath, 0);
      }
      if (!committedHls &&
          !hadActualOutputBefore &&
          item.mediaReference?.downloadUrl != null) {
        final latest = _store[workId];
        if (latest != null &&
            latest.actualOutputPaths.containsKey(item.relativePath)) {
          _store[workId] = latest.copyWith(
            actualOutputPaths: {...latest.actualOutputPaths}
              ..remove(item.relativePath),
          );
          _store.notifyTaskChanged(changedWorkIds: {workId});
        }
      }
      final latest = _store[workId];
      if (latest != null &&
          latest.fileProgressFractions.containsKey(item.relativePath)) {
        _store[workId] = latest.copyWith(
          fileProgressFractions: {...latest.fileProgressFractions}
            ..remove(item.relativePath),
        );
        _store.notifyProgressChanged(workId);
      }
      _setFileRetryAttempt(workId, item.relativePath, null);
      try {
        await _outputs.deleteFileIfPresent(staging);
      } catch (_) {
        // Best-effort cleanup; never override a completed transfer or cancellation.
      } finally {
        lease.release();
      }
    }
  }

  Future<DownloadWriteResult> _downloadItem(
    PlannedDownloadFile item, {
    required String workId,
    required AsmrDownloadTaskSnapshot task,
    required String workRootPath,
    required AsmrDownloadConflictPolicy conflictPolicy,
    required HttpClient client,
  }) async {
    throwIfCancelled(workId);
    if (item.isCover) {
      return _downloadCoverItem(
        item,
        workId: workId,
        task: task,
        conflictPolicy: conflictPolicy,
        client: client,
      );
    }
    final normalizedRelativePath = _planner.validatedDownloadRelativePath(
      item.relativePath,
    );
    // The task saves its own work metadata before transferring remote files.
    if (task.saveMetadata &&
        normalizedRelativePath.toLowerCase() == audioDetailDocumentName) {
      return DownloadWriteResult.skipped(bytesDownloaded: item.size);
    }
    final preserveExistingJson =
        path
            .extension(
              PathMatcher.isContentUri(workRootPath)
                  ? normalizedRelativePath
                  : _planner.localRelativePath(normalizedRelativePath),
            )
            .toLowerCase() ==
        '.json';
    final jsonLocation = preserveExistingJson
        ? _outputs.jsonDownloadLocation(workRootPath, normalizedRelativePath)
        : null;
    final targetPath = _planner.joinFolderPath(
      workRootPath,
      normalizedRelativePath,
    );
    final localTargetPath = PathMatcher.isContentUri(workRootPath)
        ? null
        : targetPath;
    final localTargetFile = localTargetPath == null
        ? null
        : localDownloadFile(localTargetPath);
    final skip = conflictPolicy == AsmrDownloadConflictPolicy.skip;
    if (localTargetPath == null && !skip && !preserveExistingJson) {
      // Check SAF access before starting a potentially expensive transfer.
      await _outputs.outputPathExists(targetPath);
    }
    if (preserveExistingJson
        ? await _outputs.outputPathExists(targetPath)
        : skip &&
              (await _inspectSkipTarget(task, item, targetPath))?.valid ==
                  true) {
      return DownloadWriteResult.skipped(bytesDownloaded: item.size);
    }
    if (jsonLocation != null) {
      // The exact path has already been checked without reading its bytes.
      // The document store additionally handles case aliases and recovery.
      final existingJson = await _outputs.jsonDocuments.read(jsonLocation);
      if (existingJson.status == JsonDocumentReadStatus.found) {
        return DownloadWriteResult.skipped(bytesDownloaded: item.size);
      }
    }
    await localTargetFile?.parent.create(recursive: true);

    final stagingFile = await _prepareStagingFile(
      workId: workId,
      workRootPath: workRootPath,
      relativePath: normalizedRelativePath,
      localTargetPath: localTargetPath,
      forcePersistent: localTargetPath == null || jsonLocation != null,
    );
    final tempResult = await _downloadToTemporaryFile(
      item,
      workId: workId,
      client: client,
      stagingFile: stagingFile,
      // JSON validation and SAF transport use whole byte arrays.
      maxBytes: jsonLocation == null ? null : 8 * 1024 * 1024,
    );
    if (tempResult == null) {
      return const DownloadWriteResult.failure(bytesDownloaded: 0);
    }

    try {
      throwIfCancelled(workId);
      final extension = path.extension(item.relativePath).toLowerCase();
      if (!item.isCover &&
          item.mediaReference?.isHls != true &&
          remoteMediaAudioExtensions.contains(extension)) {
        final mime = tempResult.mimeType?.toLowerCase();
        if (mime != null &&
            (mime.startsWith('text/html') ||
                mime.startsWith('application/xhtml+xml') ||
                mime.startsWith('application/json'))) {
          return DownloadWriteResult.failure(
            bytesDownloaded: tempResult.bytesDownloaded,
          );
        }
        try {
          await _rejectAudioErrorPage(tempResult.file);
        } on FormatException {
          return DownloadWriteResult.failure(
            bytesDownloaded: tempResult.bytesDownloaded,
          );
        }
      }
      if (jsonLocation != null) {
        final parentRelative = path.posix.dirname(normalizedRelativePath);
        if (parentRelative != '.' &&
            !await _outputs.ensureFolderPath(
              basePath: workRootPath,
              relativePath: parentRelative,
              overwrite: false,
            )) {
          return DownloadWriteResult.failure(
            bytesDownloaded: tempResult.bytesDownloaded,
          );
        }
        final write = await _outputs.jsonDocuments.write(
          location: jsonLocation,
          bytes: await tempResult.file.readAsBytes(),
          mode: JsonDocumentWriteMode.createIfAbsent,
        );
        if (write.status == JsonDocumentWriteStatus.preserved) {
          return DownloadWriteResult.skipped(
            bytesDownloaded: tempResult.bytesDownloaded,
          );
        }
        if (write.status != JsonDocumentWriteStatus.created) {
          return DownloadWriteResult.failure(
            bytesDownloaded: tempResult.bytesDownloaded,
          );
        }
        _outputs.createdOutputPaths[workId]?.add(
          _planner.joinFolderPath(workRootPath, normalizedRelativePath),
        );
        _outputs.recordCreatedJson(
          workId,
          _planner.joinFolderPath(workRootPath, normalizedRelativePath),
          jsonLocation,
          write,
        );
        return DownloadWriteResult.success(
          bytesDownloaded: tempResult.bytesDownloaded,
        );
      }
      final outcome = await _commitStagedOutput(
        task: task,
        item: item,
        staging: tempResult.file,
        workRootPath: workRootPath,
        relativePath: normalizedRelativePath,
        targetPath: targetPath,
        conflictPolicy: conflictPolicy,
      );
      if (outcome == _CommitOutcome.skipped) {
        return DownloadWriteResult.skipped(
          bytesDownloaded: tempResult.bytesDownloaded,
        );
      }
      if (outcome != _CommitOutcome.committed) {
        return DownloadWriteResult.failure(
          bytesDownloaded: tempResult.bytesDownloaded,
        );
      }
      return DownloadWriteResult.success(
        bytesDownloaded: tempResult.bytesDownloaded,
      );
    } finally {
      await _cleanupTempResult(
        tempResult,
        workId: workId,
        relativePath: item.relativePath,
      );
    }
  }

  Future<DownloadWriteResult> _downloadCoverItem(
    PlannedDownloadFile item, {
    required String workId,
    required AsmrDownloadTaskSnapshot task,
    required AsmrDownloadConflictPolicy conflictPolicy,
    required HttpClient client,
  }) async {
    throwIfCancelled(workId);
    final knownExtension = _planner.coverUrlExtension(item.url);
    final knownTargetPath = knownExtension == null
        ? task.coverOutputPath
        : _planner.joinFolderPath(
            task.workRootPath,
            'cover/${item.coverFileStem!}$knownExtension',
          );
    if (knownTargetPath != null &&
        conflictPolicy == AsmrDownloadConflictPolicy.skip &&
        (await _inspectSkipTarget(task, item, knownTargetPath))?.valid ==
            true) {
      return const DownloadWriteResult.skipped(bytesDownloaded: 0);
    }
    // Local commits rename the staging file, which must stay on the target volume.
    final stagingFile = await _prepareStagingFile(
      workId: workId,
      workRootPath: task.workRootPath,
      relativePath: item.relativePath,
    );
    final tempResult = await _downloadToTemporaryFile(
      item,
      workId: workId,
      client: client,
      stagingFile: stagingFile,
    );
    if (tempResult == null) {
      return const DownloadWriteResult.failure(bytesDownloaded: 0);
    }

    try {
      throwIfCancelled(workId);
      if (tempResult.bytesDownloaded <= 0) {
        return const DownloadWriteResult.failure(bytesDownloaded: 0);
      }
      var mime = tempResult.mimeType?.toLowerCase();
      if (mime == 'application/octet-stream' || mime == null) {
        final header = await tempResult.file
            .openRead(0, tempResult.bytesDownloaded.clamp(1, 64))
            .first;
        mime = detectCoverMimeType('', header);
      }
      if (mime == null || !mime.startsWith('image/')) {
        return const DownloadWriteResult.failure(bytesDownloaded: 0);
      }
      throwIfCancelled(workId);
      if (!await _outputs.ensureFolderPath(
        basePath: task.workRootPath,
        relativePath: 'cover',
        overwrite: false,
      )) {
        return const DownloadWriteResult.failure(bytesDownloaded: 0);
      }

      final extension = _planner.coverExtension(item.url, mime);
      final relativePath = 'cover/${item.coverFileStem!}$extension';
      final targetPath = _planner.joinFolderPath(
        task.workRootPath,
        relativePath,
      );
      final outcome = await _commitStagedOutput(
        task: task,
        item: item,
        staging: tempResult.file,
        workRootPath: task.workRootPath,
        relativePath: relativePath,
        targetPath: targetPath,
        conflictPolicy: conflictPolicy,
      );
      if (outcome == _CommitOutcome.skipped) {
        return const DownloadWriteResult.skipped(bytesDownloaded: 0);
      }
      if (outcome != _CommitOutcome.committed) {
        return const DownloadWriteResult.failure(bytesDownloaded: 0);
      }

      final currentTask = _store[workId];
      if (currentTask != null) {
        _store[workId] = currentTask.copyWith(coverOutputPath: targetPath);
      }
      return const DownloadWriteResult.success(bytesDownloaded: 0);
    } finally {
      await _cleanupTempResult(
        tempResult,
        workId: workId,
        relativePath: item.relativePath,
      );
    }
  }

  Future<_TemporaryDownloadResult?> _downloadToTemporaryFile(
    PlannedDownloadFile item, {
    required String workId,
    required HttpClient client,
    required File stagingFile,
    int? maxBytes,
  }) async {
    final tempFile = stagingFile;
    await tempFile.parent.create(recursive: true);
    final sidecarFile = _entityTagSidecarFile(tempFile);
    final cacheLease = AppCacheService.protectPaths(<String>[
      stripWindowsExtendedLocalPath(tempFile.path),
      stripWindowsExtendedLocalPath(sidecarFile.path),
    ]);
    var leaseTransferred = false;
    try {
      for (var attempt = 0; ; attempt++) {
        throwIfCancelled(workId);
        final result = await _downloadToTemporaryFileAttempt(
          item,
          workId: workId,
          client: client,
          stagingFile: stagingFile,
          allowResume: true,
          maxBytes: maxBytes ?? item.maxBytes,
        );
        throwIfCancelled(workId);
        if (result.bytesDownloaded case final bytesDownloaded?) {
          if (item.mediaReference?.isHls == true) {
            try {
              await validateAsmrAudioFile(tempFile);
            } on FormatException catch (error, stackTrace) {
              AppLogService.error(
                'asmr_download_invalid_original path=${item.relativePath}',
                error: error,
                stackTrace: stackTrace,
              );
              throw const AsmrOriginalUnavailable();
            }
          }
          await tempFile.setLastModified(DateTime.now());
          leaseTransferred = true;
          return _TemporaryDownloadResult(
            file: tempFile,
            bytesDownloaded: bytesDownloaded,
            mimeType: result.mimeType,
            cacheLease: cacheLease,
          );
        }

        final maxRetries =
            _store[workId]?.automaticFileRetryCount ??
            kMaxAsmrDownloadRetryCount;
        if (!result.retryable || attempt >= maxRetries) {
          if (result.error case final error?) {
            AppLogService.error(
              'asmr_download_transfer_failed path=${item.relativePath}',
              error: error,
              stackTrace: result.stackTrace,
            );
          }
          final error = result.error;
          if (item.mediaReference?.isHls == true &&
              (error is SocketException ||
                  error is HandshakeException ||
                  error is TimeoutException ||
                  error is HttpException ||
                  error is FormatException)) {
            // Exhausted network retries do not imply the file is missing.
            // The HLS URL is an independent representation of this chapter.
            throw const AsmrOriginalUnavailable();
          }
          return null;
        }

        final retryAttempt = attempt + 1;
        AppLogService.warning(
          'asmr_download_transfer_retry path=${item.relativePath} '
          'attempt=$retryAttempt/$maxRetries',
          error: result.error,
          stackTrace: result.stackTrace,
        );
        await _waitForFileRetry(workId, item.relativePath, retryAttempt);
      }
    } on DownloadCancelled {
      rethrow;
    } finally {
      _setFileRetryAttempt(workId, item.relativePath, null);
      if (!leaseTransferred) {
        try {
          if (!isPaused(workId) && !isDisposed()) {
            await _outputs.deleteFileIfPresent(sidecarFile);
            if (await tempFile.exists()) {
              await tempFile.delete();
            }
            _setFileEntityTag(workId, item.relativePath, null);
          }
        } catch (_) {
          // Incomplete staging file cleanup is best effort.
        } finally {
          cacheLease.release();
        }
      }
    }
  }

  Future<_TemporaryDownloadAttempt> _downloadToTemporaryFileAttempt(
    PlannedDownloadFile item, {
    required String workId,
    required HttpClient client,
    required File stagingFile,
    required bool allowResume,
    required int? maxBytes,
  }) async {
    var received = 0;
    HttpClientRequest? openedRequest;
    HttpClientResponse? unconsumedResponse;
    var responseConsumed = false;
    try {
      try {
        received = await stagingFile.length();
      } on FileSystemException {
        if (await stagingFile.exists()) rethrow;
      }
      if (maxBytes != null && (item.size > maxBytes || received > maxBytes)) {
        return _TemporaryDownloadAttempt.failure(
          retryable: false,
          error: FileSystemException(
            'Download exceeds the maximum allowed size.',
            item.relativePath,
          ),
          stackTrace: StackTrace.current,
        );
      }
      final savedTag = await _readSavedEntityTag(
        workId,
        item.relativePath,
        stagingFile,
      );
      if (received > 0 &&
          (!allowResume ||
              savedTag == null ||
              (item.size > 0 && received >= item.size))) {
        await _resetStaging(workId, item, stagingFile);
        received = 0;
      }
      if (item.countsTowardByteProgress) {
        _store.reconcileLiveFileProgress(workId, item.relativePath, received);
      }
      const requestTimeout = Duration(seconds: 15);
      const downloadIdleTimeout = Duration(seconds: 30);
      throwIfCancelled(workId);
      final originalUrl = item.mediaReference?.isHls == true
          ? item.mediaReference!.downloadUrl!
          : item.url;
      final resolvedUrl = item.mediaReference?.isHls == true
          ? await resolveAsmrOriginalUrl(client, originalUrl)
          : originalUrl;
      final uri = Uri.parse(resolvedUrl);
      final request = await client.getUrl(uri).timeout(requestTimeout);
      openedRequest = request;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        item.mediaReference?.isHls == true
            ? japaneseAsmrDownloadUserAgent
            : 'Doujin Audio downloader',
      );
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      for (final header in asmrMediaRequestHeadersForUrl(resolvedUrl).entries) {
        request.headers.set(header.key, header.value);
      }
      if (received > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$received-');
        request.headers.set(HttpHeaders.ifRangeHeader, savedTag!);
      }
      final response = await request.close().timeout(requestTimeout);
      unconsumedResponse = response;

      Future<void> discardResponse() async {
        unconsumedResponse = null;
        await response.listen(null).cancel();
      }

      Future<_TemporaryDownloadAttempt> retryWithoutRange() async {
        try {
          await discardResponse();
        } catch (_) {
          // The retry uses a new response even if cancellation already won.
        }
        await _resetStaging(workId, item, stagingFile);
        return _downloadToTemporaryFileAttempt(
          item,
          workId: workId,
          client: client,
          stagingFile: stagingFile,
          allowResume: false,
          maxBytes: maxBytes,
        );
      }

      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
          received > 0 &&
          allowResume) {
        return retryWithoutRange();
      }
      if (response.statusCode != HttpStatus.ok &&
          response.statusCode != HttpStatus.partialContent) {
        try {
          await discardResponse();
        } catch (_) {
          // The status code is sufficient to classify this attempt.
        }
        // LAN advertises a lazy cover endpoint even for folders without artwork.
        if (item.isCover &&
            response.statusCode == HttpStatus.notFound &&
            _store[workId]?.work.sourceType == 'remote-source' &&
            uri.path.contains('/api/v1/covers/')) {
          throw const _MissingLanCover();
        }
        if (item.mediaReference?.isHls == true &&
            (response.statusCode == HttpStatus.forbidden ||
                response.statusCode == HttpStatus.notFound ||
                response.statusCode == HttpStatus.gone)) {
          throw const AsmrOriginalUnavailable();
        }
        final error = HttpException(
          'Download failed with HTTP ${response.statusCode}.',
          uri: uri,
        );
        return _TemporaryDownloadAttempt.failure(
          retryable: _isRetryableDownloadStatus(response.statusCode),
          error: error,
          stackTrace: StackTrace.current,
        );
      }

      final encoding = response.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      if (encoding != null && encoding.trim().toLowerCase() != 'identity') {
        try {
          await discardResponse();
        } catch (_) {
          // Byte ranges and file lengths require the identity representation.
        }
        return _TemporaryDownloadAttempt.failure(
          retryable: false,
          error: HttpException(
            'Download response used an unsupported content encoding.',
            uri: uri,
          ),
          stackTrace: StackTrace.current,
        );
      }

      var responseStart = 0;
      int? rangeTotal;
      final responseTag = strongDownloadEntityTag(
        response.headers.value(HttpHeaders.etagHeader),
      );
      if (response.statusCode == HttpStatus.partialContent) {
        final contentRange = response.headers.value(
          HttpHeaders.contentRangeHeader,
        );
        if (received <= 0 ||
            responseTag != savedTag ||
            !isValidDownloadContentRange(
              contentRange,
              expectedStart: received,
              responseLength: response.contentLength,
              expectedTotal: item.size,
            )) {
          if (received > 0 && allowResume) return retryWithoutRange();
          await discardResponse();
          return _TemporaryDownloadAttempt.failure(
            retryable: true,
            error: HttpException(
              'Download response did not match the requested entity and byte range.',
              uri: uri,
            ),
            stackTrace: StackTrace.current,
          );
        }
        responseStart = received;
        rangeTotal = int.parse(contentRange!.split('/').last);
      }
      if (responseStart == 0 && received > 0) {
        await _resetStaging(workId, item, stagingFile);
        received = 0;
      }
      if (maxBytes != null &&
          (received > maxBytes ||
              (response.contentLength > 0 &&
                  received + response.contentLength > maxBytes))) {
        await discardResponse();
        return _TemporaryDownloadAttempt.failure(
          retryable: false,
          error: FileSystemException(
            'Download exceeds the maximum allowed size.',
            item.relativePath,
          ),
          stackTrace: StackTrace.current,
        );
      }
      throwIfCancelled(workId);
      final responseTotal = rangeTotal ?? response.contentLength;
      if (responseTotal > 0 && item.size <= 0) {
        _setFileTotalBytes(workId, item, responseTotal);
      }
      // A durable identity must precede its bytes; otherwise a restart could
      // append a new entity's suffix to an older staging prefix. Large files
      // store this in a lightweight sidecar next to the staging file instead
      // of serializing the entire download queue into AppPreferences.
      final expectedTotalBytes = responseTotal > 0 ? responseTotal : item.size;
      await _persistFileEntityTag(
        workId,
        item,
        stagingFile,
        responseTag,
        expectedTotalBytes: expectedTotalBytes,
      );
      throwIfCancelled(workId);
      final sink = stagingFile.openWrite(
        mode: responseStart > 0 ? FileMode.append : FileMode.write,
      );
      try {
        unconsumedResponse = null;
        await sink.addStream(
          response
              .timeout(downloadIdleTimeout)
              .asyncMap(_store.pace)
              .map((chunk) {
                throwIfCancelled(workId);
                received += chunk.length;
                if (maxBytes != null && received > maxBytes) {
                  throw FileSystemException(
                    'Download exceeds the maximum allowed size.',
                    item.relativePath,
                  );
                }
                if (item.countsTowardByteProgress) {
                  _store.recordDownloadChunk(
                    workId,
                    item.relativePath,
                    chunk.length,
                    received,
                  );
                }
                return chunk;
              })
              .transform(_coalesceDownloadChunks),
        );
        await sink.flush();
      } finally {
        await sink.close();
      }
      if ((response.contentLength >= 0 &&
              received - responseStart != response.contentLength) ||
          (rangeTotal != null && received != rangeTotal) ||
          (item.size > 0 && received != item.size) ||
          (received == 0 &&
              !item.isCover &&
              item.mediaReference?.isHls != true &&
              remoteMediaAudioExtensions.contains(
                path.extension(item.relativePath).toLowerCase(),
              ))) {
        return _TemporaryDownloadAttempt.failure(
          retryable: true,
          error: HttpException(
            received == 0
                ? 'Download response returned an empty audio file.'
                : 'Download response ended before the file was complete.',
            uri: uri,
          ),
          stackTrace: StackTrace.current,
        );
      }
      if (item.size <= 0) _setFileTotalBytes(workId, item, received);
      responseConsumed = true;
      return _TemporaryDownloadAttempt.success(
        received,
        mimeType: response.headers.contentType?.mimeType,
      );
    } on _MissingLanCover {
      rethrow;
    } on AsmrOriginalUnavailable {
      rethrow;
    } on DownloadCancelled {
      rethrow;
    } catch (error, stackTrace) {
      throwIfCancelled(workId);
      return _TemporaryDownloadAttempt.failure(
        retryable: _isRetryableDownloadError(error),
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      // Header validation or persistence can fail before subscribing to the
      // body. Retire that response as well as any interrupted stream.
      await unconsumedResponse?.listen(null).cancel();
      if (!responseConsumed) {
        openedRequest?.abort();
      }
    }
  }

  Future<void> _resetStaging(
    String workId,
    PlannedDownloadFile item,
    File staging,
  ) async {
    throwIfCancelled(workId);
    // Clear the old identity before deleting/truncating its bytes, then persist
    // the replacement identity before opening the next response's sink.
    await _persistFileEntityTag(
      workId,
      item,
      staging,
      null,
      expectedTotalBytes: item.size,
    );
    throwIfCancelled(workId);
    await _outputs.deleteFileIfPresent(staging);
    if (_store.durableFileEntityTag(workId, item.relativePath) == null) {
      await _outputs.deleteFileIfPresent(_entityTagSidecarFile(staging));
    }
    if (item.countsTowardByteProgress) {
      _store.reconcileLiveFileProgress(workId, item.relativePath, 0);
    }
  }

  bool _shouldPersistEntityTagSidecar(
    PlannedDownloadFile item,
    int expectedTotalBytes,
  ) {
    if (expectedTotalBytes > 0 && expectedTotalBytes < _etagSidecarMinBytes) {
      return false;
    }
    if (expectedTotalBytes <= 0 &&
        (item.isCover ||
            _smallNonResumableExtensions.contains(
              path.extension(item.relativePath).toLowerCase(),
            ))) {
      return false;
    }
    return true;
  }

  Future<String?> _readSavedEntityTag(
    String workId,
    String relativePath,
    File stagingFile,
  ) async {
    final sidecar = _entityTagSidecarFile(stagingFile);
    try {
      if (await sidecar.exists()) {
        final raw = (await sidecar.readAsString()).trim();
        return strongDownloadEntityTag(raw.isEmpty ? null : raw);
      }
    } on FileSystemException {
      if (await sidecar.exists()) return null;
    }
    return strongDownloadEntityTag(
      _store[workId]?.fileEntityTags[relativePath],
    );
  }

  Future<void> _persistFileEntityTag(
    String workId,
    PlannedDownloadFile item,
    File stagingFile,
    String? tag, {
    required int expectedTotalBytes,
  }) async {
    _setFileEntityTag(workId, item.relativePath, tag);
    final sidecar = _entityTagSidecarFile(stagingFile);
    final durableStoreTag = _store.durableFileEntityTag(
      workId,
      item.relativePath,
    );
    final conflictsWithDurableStore =
        durableStoreTag != null && durableStoreTag != tag;
    if (tag == null) {
      if (conflictsWithDurableStore) {
        await sidecar.writeAsString('', flush: true);
      } else {
        await _outputs.deleteFileIfPresent(sidecar);
      }
      return;
    }
    if (_shouldPersistEntityTagSidecar(item, expectedTotalBytes) ||
        conflictsWithDurableStore) {
      await sidecar.writeAsString(tag, flush: true);
    } else {
      await _outputs.deleteFileIfPresent(sidecar);
    }
  }

  void _setFileTotalBytes(String workId, PlannedDownloadFile item, int bytes) {
    if (!item.countsTowardByteProgress) return;
    final task = _store[workId];
    if (task == null) return;
    final previous = task.fileTotalBytes[item.relativePath] ?? item.size;
    if (previous == bytes) return;
    _store[workId] = task.copyWith(
      totalBytes: task.totalBytes - previous + bytes,
      fileTotalBytes: {...task.fileTotalBytes, item.relativePath: bytes},
    );
    _store.notifyProgressChanged(workId);
  }

  void _setFileEntityTag(String workId, String relativePath, String? tag) {
    final task = _store[workId];
    if (task == null || task.fileEntityTags[relativePath] == tag) return;
    final tags = Map<String, String>.from(task.fileEntityTags);
    if (tag == null) {
      tags.remove(relativePath);
    } else {
      tags[relativePath] = tag;
    }
    _store[workId] = task.copyWith(fileEntityTags: tags);
    _store.notifyProgressChanged(workId);
  }

  bool _isRetryableDownloadStatus(int statusCode) {
    return statusCode == HttpStatus.requestTimeout ||
        statusCode == HttpStatus.tooManyRequests ||
        statusCode >= HttpStatus.internalServerError;
  }

  bool _isRetryableDownloadError(Object error) {
    return error is TimeoutException ||
        error is SocketException ||
        error is HandshakeException ||
        error is HttpException;
  }

  Future<void> _waitForFileRetry(
    String workId,
    String relativePath,
    int attempt,
  ) async {
    _setFileRetryAttempt(workId, relativePath, attempt);
    try {
      final delay = _automaticFileRetryDelay * attempt;
      final token = _cancellationTokenFor?.call(workId);
      if (token != null) {
        try {
          await token.delay(delay);
        } on AsmrRequestCancelled {
          throw const DownloadCancelled();
        }
        throwIfCancelled(workId);
        return;
      }
      final elapsed = Stopwatch()..start();
      // Longer backoffs must not hold up pause, cancel or shutdown.
      const cancellationCheckInterval = Duration(milliseconds: 100);
      while (elapsed.elapsed < delay) {
        throwIfCancelled(workId);
        final remaining = delay - elapsed.elapsed;
        await Future<void>.delayed(
          remaining < cancellationCheckInterval
              ? remaining
              : cancellationCheckInterval,
        );
      }
      throwIfCancelled(workId);
    } finally {
      _setFileRetryAttempt(workId, relativePath, null);
    }
  }

  void _setFileRetryAttempt(String workId, String relativePath, int? attempt) {
    if (isDisposed()) return;
    final task = _store[workId];
    if (task == null) return;
    final attempts = Map<String, int>.from(task.fileRetryAttempts);
    if (attempt == null) {
      if (attempts.remove(relativePath) == null) return;
    } else {
      if (attempts[relativePath] == attempt) return;
      attempts[relativePath] = attempt;
    }
    _store[workId] = task.copyWith(fileRetryAttempts: attempts);
    _store.notifyProgressChanged(workId);
  }
}

class _TemporaryDownloadResult {
  const _TemporaryDownloadResult({
    required this.file,
    required this.bytesDownloaded,
    required this.mimeType,
    required this.cacheLease,
  });

  final File file;
  final int bytesDownloaded;
  final String? mimeType;
  final CachePathLease cacheLease;
}

class _TemporaryDownloadAttempt {
  const _TemporaryDownloadAttempt.success(
    int bytesDownloaded, {
    String? mimeType,
  }) : this._(
         bytesDownloaded: bytesDownloaded,
         retryable: false,
         mimeType: mimeType,
       );

  const _TemporaryDownloadAttempt.failure({
    required bool retryable,
    Object? error,
    StackTrace? stackTrace,
  }) : this._(
         bytesDownloaded: null,
         retryable: retryable,
         error: error,
         stackTrace: stackTrace,
       );

  const _TemporaryDownloadAttempt._({
    required this.bytesDownloaded,
    required this.retryable,
    this.mimeType,
    this.error,
    this.stackTrace,
  });

  final int? bytesDownloaded;
  final bool retryable;
  final String? mimeType;
  final Object? error;
  final StackTrace? stackTrace;
}

const int _kDownloadWriteBufferBytes = 128 * 1024;

final StreamTransformer<List<int>, List<int>> _coalesceDownloadChunks =
    StreamTransformer<List<int>, List<int>>.fromBind((stream) async* {
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in stream) {
        if (buffer.isEmpty && chunk.length >= _kDownloadWriteBufferBytes) {
          yield chunk;
          continue;
        }
        buffer.add(chunk);
        if (buffer.length >= _kDownloadWriteBufferBytes) {
          yield buffer.takeBytes();
        }
      }
      if (buffer.isNotEmpty) {
        yield buffer.takeBytes();
      }
    });

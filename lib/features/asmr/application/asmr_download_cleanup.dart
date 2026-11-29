import '../domain/asmr_download.dart';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import '../../../core/media/audio_detail.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/persistence/json_document_store.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../library/data/audio_detail_json_codec.dart';
import 'asmr_download_io.dart';
import 'asmr_download_models.dart';
import 'asmr_download_internal_models.dart';
import 'asmr_download_planner.dart';

class AsmrDownloadOutputStore {
  AsmrDownloadOutputStore({
    required FileCachePlatformGateway fileCacheGateway,
    required JsonDocumentStore jsonDocumentStore,
    required Future<Directory> Function() stagingDirectoryProvider,
  }) : _fileCacheGateway = fileCacheGateway,
       _jsonDocumentStore = jsonDocumentStore,
       _stagingDirectoryProvider = stagingDirectoryProvider;
  final FileCachePlatformGateway _fileCacheGateway;
  final JsonDocumentStore _jsonDocumentStore;
  final Future<Directory> Function() _stagingDirectoryProvider;
  final Map<String, Set<String>> createdOutputPaths = {};
  final Map<String, Map<String, CreatedDownloadJsonDocument>>
  createdJsonDocuments = {};
  static const _planner = AsmrDownloadPlanner();
  static const _audioDetailJsonCodec = AudioDetailJsonCodec();
  JsonDocumentStore get jsonDocuments => _jsonDocumentStore;
  FileCachePlatformGateway get gateway => _fileCacheGateway;

  PersistedDownloadTask capturePersistenceSnapshot(
    AsmrDownloadTaskSnapshot task,
  ) => PersistedDownloadTask(
    task: task,
    // Transfers can mutate ownership while this snapshot waits for an older
    // write. Freeze ownership now; the task and its tree are already immutable.
    createdOutputPaths: Set<String>.unmodifiable(
      createdOutputPaths[task.work.workKey] ?? const <String>{},
    ),
    createdJsonDocuments: Map<String, CreatedDownloadJsonDocument>.unmodifiable(
      createdJsonDocuments[task.work.workKey] ??
          const <String, CreatedDownloadJsonDocument>{},
    ),
  );

  Future<String> prepareTask(AsmrDownloadTaskSnapshot task) async {
    final workId = task.work.workKey;
    final normalizedDestination = task.destinationRoot;
    final workFolderName = task.workFolderName;
    final conflictPolicy = task.conflictPolicy;
    createdOutputPaths.putIfAbsent(workId, () => <String>{});
    createdJsonDocuments.putIfAbsent(
      workId,
      () => <String, CreatedDownloadJsonDocument>{},
    );
    if (PathMatcher.isContentUri(normalizedDestination)) {
      final actualName = await _fileCacheGateway.ensureFolderPath(
        folder: normalizedDestination,
        relativePath: workFolderName,
        overwrite: conflictPolicy == AsmrDownloadConflictPolicy.overwrite,
      );
      if (actualName != null && actualName.isNotEmpty) return actualName;
    } else if (await ensureFolderPath(
      basePath: normalizedDestination,
      relativePath: workFolderName,
      overwrite: conflictPolicy == AsmrDownloadConflictPolicy.overwrite,
    )) {
      return workFolderName;
    }
    throw const FileSystemException('Unable to create download folder.');
  }

  Future<bool> saveTaskMetadata(
    AsmrDownloadTaskSnapshot task,
    AudioDetail backup,
  ) async {
    final backupPath = _planner.joinFolderPath(
      task.workRootPath,
      'doujin-audio.json',
    );
    final location = JsonDocumentLocation.folderChild(
      folder: task.workRootPath,
      name: 'doujin-audio.json',
    );
    final write = await writeWorkDetailBackup(backup, location);
    final metadataCreated = write.status == JsonDocumentWriteStatus.created;
    if (metadataCreated) {
      createdOutputPaths[task.work.workKey]?.add(backupPath);
      recordCreatedJson(task.work.workKey, backupPath, location, write);
    }
    return metadataCreated;
  }

  Future<void> deleteTaskDownloadedFiles(
    AsmrDownloadTaskSnapshot task, {
    Map<String, CreatedDownloadJsonDocument> createdJsonDocs = const {},
  }) async {
    final workRootPath = task.workRootPath;
    final isSaf = PathMatcher.isContentUri(workRootPath);

    final filesToDelete = <String>{...?createdOutputPaths[task.work.workKey]};
    final localFilesRemoved = <String>{};

    // JSON documents must be deleted with their recorded revision. A skipped
    // file, or a document changed after download, belongs to the user.
    for (final entry in createdJsonDocs.entries) {
      filesToDelete.remove(entry.key);
      final deleted = await _jsonDocumentStore.delete(
        location: entry.value.location,
        expectedRevision: entry.value.revision,
      );
      if (deleted.status == JsonDocumentDeleteStatus.conflict &&
          deleted.error != 'revision_mismatch') {
        throw FileSystemException(
          deleted.error ?? 'Unable to delete downloaded JSON.',
          entry.key,
        );
      }
      if (!isSaf && deleted.status != JsonDocumentDeleteStatus.conflict) {
        localFilesRemoved.add(entry.key);
      }
    }

    // Legacy tasks may lack a revision token for their JSON documents.
    for (final targetPath in filesToDelete) {
      if (targetPath.toLowerCase().endsWith('.json')) continue;
      if (PathMatcher.isContentUri(targetPath)) {
        final deleted = await _fileCacheGateway.deleteDocumentPath(targetPath);
        if (!deleted &&
            await _fileCacheGateway.documentPathExists(targetPath)) {
          throw FileSystemException(
            'Unable to delete downloaded file.',
            targetPath,
          );
        }
      } else {
        await deleteFileIfPresent(localDownloadFile(targetPath));
        if (targetPath.endsWith('.doujin.part')) {
          await deleteFileIfPresent(localDownloadFile('$targetPath.etag'));
        }
        if (!isSaf) localFilesRemoved.add(targetPath);
      }
    }

    if (localFilesRemoved.isEmpty) return;
    final workRoot = path.normalize(
      path.absolute(stripWindowsExtendedLocalPath(workRootPath)),
    );
    final destination = path.normalize(
      path.absolute(stripWindowsExtendedLocalPath(task.destinationRoot)),
    );
    final pruneWorkRoot =
        !path.equals(workRoot, destination) &&
        workRoot != path.rootPrefix(workRoot);
    // Only ancestors of owned files may have been emptied by this cleanup.
    final directories = <String>{};
    for (final file in localFilesRemoved) {
      final normalized = path.normalize(
        path.absolute(stripWindowsExtendedLocalPath(file)),
      );
      if (!path.isWithin(workRoot, normalized)) continue;
      var directory = path.dirname(normalized);
      while (!path.equals(directory, workRoot)) {
        if (!directories.add(directory)) break;
        directory = path.dirname(directory);
      }
      if (pruneWorkRoot) directories.add(workRoot);
    }
    final deepestFirst = directories.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final directory in deepestFirst) {
      await _pruneEmptyDirectory(localDownloadDirectory(directory));
    }
  }

  Future<void> _pruneEmptyDirectory(Directory directory) async {
    try {
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          !await directory.list(followLinks: false).isEmpty) {
        return;
      }
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          await directory.delete();
          return;
        } on FileSystemException {
          if (attempt < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      }
    } on FileSystemException {
      // Directory pruning is best-effort during cleanup.
    }
  }

  Future<void> deleteFileIfPresent(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      if (await file.exists()) rethrow;
    }
  }

  Future<bool> outputPathExists(String outputPath) async {
    if (PathMatcher.isContentUri(outputPath)) {
      return _fileCacheGateway.documentPathExists(outputPath);
    }
    return localDownloadFile(outputPath).exists();
  }

  Future<void> cleanupCancelledTask(String workId) async {
    for (final createdPath in createdOutputPaths[workId] ?? const <String>{}) {
      try {
        final createdJson = createdJsonDocuments[workId]?[createdPath];
        if (createdJson != null) {
          await _jsonDocumentStore.delete(
            location: createdJson.location,
            expectedRevision: createdJson.revision,
          );
          continue;
        }
        if (createdPath.toLowerCase().endsWith('.json')) {
          // A restored legacy task has no revision token. Preserve the JSON
          // instead of risking deletion of a document modified after download.
          continue;
        }
        if (PathMatcher.isContentUri(createdPath)) {
          await _fileCacheGateway.deleteDocumentPath(createdPath);
        } else {
          final file = localDownloadFile(createdPath);
          if (await file.exists()) {
            await file.delete();
          }
          if (createdPath.endsWith('.doujin.part')) {
            await deleteFileIfPresent(localDownloadFile('$createdPath.etag'));
          }
        }
      } catch (_) {
        // Cancellation cleanup is best effort and never removes pre-existing files.
      }
    }
  }

  Future<void> discardTaskStaging(
    AsmrDownloadTaskSnapshot task,
    List<PlannedDownloadFile> plannedFiles,
    Set<String> ownedPaths,
  ) async {
    if (ownedPaths.isEmpty) return;
    for (final item in plannedFiles) {
      final relativePath = _planner.validatedDownloadRelativePath(
        item.relativePath,
      );
      final candidatePaths = <String>{
        relativePath,
        if (!item.isCover && item.mediaReference?.isHls == true)
          _planner.hlsOutputPath(relativePath),
      };
      for (final candidate in candidatePaths) {
        final usesCache =
            PathMatcher.isContentUri(task.workRootPath) ||
            (!item.isCover &&
                path
                        .extension(_planner.localRelativePath(candidate))
                        .toLowerCase() ==
                    '.json');
        final logicalStagingPath = usesCache
            ? (await persistentStagingFile(task.workRootPath, candidate)).path
            : '${_planner.resolveLocalPathWithin(task.workRootPath, candidate)}.doujin.part';
        if (ownedPaths.contains(logicalStagingPath)) {
          await deleteFileIfPresent(
            localDownloadFile('$logicalStagingPath.etag'),
          );
          await deleteFileIfPresent(localDownloadFile(logicalStagingPath));
        }
      }
    }
  }

  Future<JsonDocumentWriteResult> writeWorkDetailBackup(
    AudioDetail detail,
    JsonDocumentLocation location,
  ) async {
    final result = await _jsonDocumentStore.write(
      location: location,
      bytes: _audioDetailJsonCodec.encodeNew(detail),
      mode: JsonDocumentWriteMode.createIfAbsent,
    );
    if (result.status == JsonDocumentWriteStatus.created ||
        result.status == JsonDocumentWriteStatus.preserved) {
      return result;
    }
    throw FileSystemException(
      'Unable to write work detail backup.',
      result.error,
    );
  }

  void recordCreatedJson(
    String workId,
    String path,
    JsonDocumentLocation location,
    JsonDocumentWriteResult result,
  ) {
    final revision = result.revision;
    if (result.status != JsonDocumentWriteStatus.created || revision == null) {
      return;
    }
    createdJsonDocuments.putIfAbsent(
      workId,
      () => <String, CreatedDownloadJsonDocument>{},
    )[path] = CreatedDownloadJsonDocument(
      location: location,
      revision: revision,
    );
  }

  Future<bool> ensureFolderPath({
    required String basePath,
    required String relativePath,
    required bool overwrite,
  }) async {
    final normalized = _planner.validatedDownloadRelativePath(relativePath);

    if (PathMatcher.isContentUri(basePath)) {
      return await _fileCacheGateway.ensureFolderPath(
            folder: basePath,
            relativePath: normalized,
            overwrite: overwrite,
          ) !=
          null;
    }

    final folder = localDownloadDirectory(
      _planner.resolveLocalPathWithin(basePath, normalized),
    );
    try {
      await folder.create(recursive: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> targetFileExists(
    String workRootPath,
    PlannedDownloadFile item, {
    String? coverOutputPath,
    String? actualOutputPath,
  }) async {
    if (item.isCover) {
      if (coverOutputPath != null && await outputPathExists(coverOutputPath)) {
        return true;
      }
      final knownExtension = _planner.coverUrlExtension(item.url);
      if (knownExtension != null) {
        final targetPath = _planner.joinFolderPath(
          workRootPath,
          'cover/${item.coverFileStem!}$knownExtension',
        );
        if (await outputPathExists(targetPath)) return true;
      }
      for (final ext in const ['.jpg', '.png', '.webp', '.jpeg', '.gif']) {
        final targetPath = _planner.joinFolderPath(
          workRootPath,
          'cover/${item.coverFileStem!}$ext',
        );
        if (await outputPathExists(targetPath)) return true;
      }
      return false;
    }
    final normalized = _planner.validatedDownloadRelativePath(
      actualOutputPath ?? item.relativePath,
    );
    final targetPath = _planner.joinFolderPath(workRootPath, normalized);
    return outputPathExists(targetPath);
  }

  JsonDocumentLocation jsonDownloadLocation(
    String workRootPath,
    String relativePath,
  ) {
    if (!PathMatcher.isContentUri(workRootPath)) {
      return JsonDocumentLocation.folderChild(
        folder: path.dirname(
          _planner.resolveLocalPathWithin(workRootPath, relativePath),
        ),
        name: path.posix.basename(_planner.localRelativePath(relativePath)),
      );
    }
    final parentRelative = path.posix.dirname(relativePath);
    final folder = parentRelative == '.'
        ? workRootPath
        : _planner.joinFolderPath(workRootPath, parentRelative);
    return JsonDocumentLocation.folderChild(
      folder: folder,
      name: path.posix.basename(relativePath),
    );
  }

  Future<String?> pickDestinationFolder({String? dialogTitle}) async {
    try {
      if (Platform.isAndroid) {
        final pathValue = await _fileCacheGateway.pickAudioFolder();
        if (pathValue != null && pathValue.isNotEmpty) {
          return pathValue;
        }
      }
    } on PlatformException {
      // Fall through to the file picker.
    } catch (_) {
      // Native folder selection is optional; fall through to the file picker.
    }

    if (!Platform.isAndroid || kIsWeb) {
      final directory = await FilePicker.getDirectoryPath(
        dialogTitle: dialogTitle ?? 'Choose download folder',
      );
      if (directory != null && directory.trim().isNotEmpty) {
        return directory.trim();
      }
    }
    return null;
  }

  Future<bool> destinationExists(String folderPath) async {
    final normalized = folderPath.trim();
    if (normalized.isEmpty) return false;
    if (PathMatcher.isContentUri(normalized)) {
      try {
        return await _fileCacheGateway.documentPathExists(normalized);
      } catch (_) {
        return false;
      }
    }
    return localDownloadDirectory(normalized).exists();
  }

  Future<File> persistentStagingFile(
    String workRootPath,
    String relativePath,
  ) async {
    final root = await _stagingDirectoryProvider();
    final key = sha256
        .convert(utf8.encode('$workRootPath|$relativePath'))
        .toString();
    return File(path.join(root.path, 'asmr_downloads', '$key.doujin.part'));
  }
}

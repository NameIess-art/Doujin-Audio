import '../domain/asmr_download.dart';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import '../../../core/media/audio_detail.dart';
import '../../../core/media/audio_detail_json_codec.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/remote_media_file.dart';
import '../../../core/persistence/json_document_store.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import 'asmr_download_io.dart';
import 'asmr_download_serialization.dart';
import 'asmr_download_models.dart';
import 'asmr_download_internal_models.dart';
import 'asmr_download_planner.dart';

typedef DownloadOutputInfo = ({String path, int length, bool valid});

enum _FingerprintCheckResult { matched, mismatched, missing, unreadable }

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
  final Map<String, Map<String, OutputFingerprint>> fingerprints = {};

  void forgetTask(String workId) {
    createdOutputPaths.remove(workId);
    createdJsonDocuments.remove(workId);
    fingerprints.remove(workId);
  }

  final Map<String, Set<String>> createdOutputPaths = {};
  final Map<String, Map<String, CreatedDownloadJsonDocument>>
  createdJsonDocuments = {};
  static const _planner = AsmrDownloadPlanner();
  static const _audioDetailJsonCodec = AudioDetailJsonCodec();
  JsonDocumentStore get jsonDocuments => _jsonDocumentStore;
  FileCachePlatformGateway get gateway => _fileCacheGateway;

  PersistedDownloadTask capturePersistenceSnapshot(
    AsmrDownloadTaskSnapshot task,
  ) => FingerprintedDownloadTask(
    fingerprints: Map.unmodifiable(fingerprints[task.work.workKey] ?? const {}),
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
      audioDetailDocumentName,
    );
    final location = JsonDocumentLocation.folderChild(
      folder: task.workRootPath,
      name: audioDetailDocumentName,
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
    required bool explicitDeletion,
  }) async {
    final workId = task.work.workKey;
    final workRootPath = task.workRootPath;
    final isSaf = PathMatcher.isContentUri(workRootPath);

    final ownedPaths = createdOutputPaths[workId];
    final ownedJson = createdJsonDocuments[workId];
    Set<String>? allowedStaging;
    Future<Set<String>> ensureAllowedStaging() async =>
        allowedStaging ??= await allowedPersistentStagingPaths(
          task,
          _planner.collectTaskFiles(task),
        );
    final filesToDelete = <String>{};
    // Overwrites also commit a fingerprint, but never enter the created set.
    // Only an explicit delete may remove those verified replacements.
    final candidates = <String>{
      ...?ownedPaths,
      if (explicitDeletion) ...?fingerprints[workId]?.keys,
    };
    for (final value in candidates) {
      if (isPathWithinTaskScope(value, workRootPath: workRootPath)) {
        filesToDelete.add(value);
      } else if (value.trim().endsWith('.doujin.part') &&
          isPathWithinTaskScope(
            value,
            workRootPath: workRootPath,
            allowedStagingPaths: await ensureAllowedStaging(),
          )) {
        filesToDelete.add(value);
      }
    }
    final localFilesRemoved = <String>{};

    // JSON documents must be deleted with their recorded revision. A skipped
    // file, or a document changed after download, belongs to the user.
    for (final entry in [...?ownedJson?.entries]) {
      if (!isPathWithinTaskScope(entry.key, workRootPath: workRootPath) ||
          !isPathWithinTaskScope(
            entry.value.location.basePath,
            workRootPath: workRootPath,
          )) {
        ownedJson?.remove(entry.key);
        continue;
      }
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
      ownedPaths?.remove(entry.key);
      ownedJson?.remove(entry.key);
    }

    // Path-only legacy records cannot prove ownership. Only private staging
    // artifacts have a lifecycle independent of committed file contents.
    for (final targetPath in filesToDelete) {
      if (targetPath.toLowerCase().endsWith('.json')) continue;
      final fingerprint = fingerprints[workId]?[targetPath];
      final staging =
          fingerprint == null &&
          !PathMatcher.isContentUri(targetPath) &&
          targetPath.endsWith('.doujin.part');
      if (!staging) {
        if (fingerprint == null) {
          ownedPaths?.remove(targetPath);
          fingerprints[workId]?.remove(targetPath);
          continue;
        }
        final check = await _verifyFingerprint(targetPath, fingerprint);
        if (check == _FingerprintCheckResult.unreadable) {
          throw FileSystemException(
            'Unable to verify downloaded file before deletion.',
            targetPath,
          );
        }
        if (check != _FingerprintCheckResult.matched) {
          ownedPaths?.remove(targetPath);
          fingerprints[workId]?.remove(targetPath);
          continue;
        }
      }
      if (PathMatcher.isContentUri(targetPath)) {
        final deleted = await _fileCacheGateway.deleteDocumentPath(targetPath);
        if (!deleted &&
            await _fileCacheGateway.documentPathExistence(targetPath) !=
                false) {
          throw FileSystemException(
            'Unable to delete downloaded file.',
            targetPath,
          );
        }
      } else {
        if (staging) {
          await deleteFileIfPresent(localDownloadFile('$targetPath.etag'));
        }
        await deleteFileIfPresent(localDownloadFile(targetPath));
        if (!isSaf) localFilesRemoved.add(targetPath);
      }
      // A retry must not delete a new file placed at a path already cleaned.
      ownedPaths?.remove(targetPath);
      fingerprints[workId]?.remove(targetPath);
    }

    if (!explicitDeletion || localFilesRemoved.isEmpty) return;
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

  void recordCommit(
    String id,
    String target,
    OutputFingerprint fingerprint, {
    required bool created,
  }) {
    (fingerprints[id] ??= {})[target] = fingerprint;
    if (created) (createdOutputPaths[id] ??= {}).add(target);
  }

  void recordCreatedBytes(String workId, String target, List<int> bytes) {
    recordCommit(workId, target, (
      sizeBytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    ), created: true);
  }

  static Future<OutputFingerprint> fingerprintFile(File file) async => (
    sizeBytes: await file.length(),
    sha256: (await sha256.bind(file.openRead()).first).toString(),
  );

  Future<_FingerprintCheckResult> _verifyFingerprint(
    String target,
    OutputFingerprint expected,
  ) async {
    try {
      if (!PathMatcher.isContentUri(target)) {
        final file = localDownloadFile(target);
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          return _FingerprintCheckResult.missing;
        }
        if (type != FileSystemEntityType.file ||
            await file.length() != expected.sizeBytes) {
          return _FingerprintCheckResult.mismatched;
        }
        return await fingerprintFile(file) == expected
            ? _FingerprintCheckResult.matched
            : _FingerprintCheckResult.mismatched;
      }
      _FingerprintCheckResult? result;
      await gateway.withLanDocument(target, (length, read) async {
        if (length != expected.sizeBytes) {
          result = _FingerprintCheckResult.mismatched;
          return;
        }
        final actual = (await sha256.bind(read(0, length)).first).toString();
        result = actual == expected.sha256
            ? _FingerprintCheckResult.matched
            : _FingerprintCheckResult.mismatched;
      });
      if (result != null) return result!;
      final existence = await gateway.documentPathExistence(target);
      return existence == false
          ? _FingerprintCheckResult.missing
          : _FingerprintCheckResult.unreadable;
    } on Exception {
      // A revoked grant or unreadable file must preserve ownership for retry
      // rather than deleting or discarding ownership permanently.
      return _FingerprintCheckResult.unreadable;
    }
  }

  Future<bool> isTruncatedPrefixOfFile(
    String target,
    File staging,
    int targetLength,
  ) async {
    if (targetLength <= 0) return false;
    try {
      final stagingLength = await staging.length();
      if (targetLength >= stagingLength) return false;
      final expectedPrefixHash = (await sha256
              .bind(staging.openRead(0, targetLength))
              .first)
          .toString();
      if (!PathMatcher.isContentUri(target)) {
        final file = localDownloadFile(target);
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await file.length() != targetLength) {
          return false;
        }
        final actualHash = (await sha256.bind(file.openRead()).first)
            .toString();
        return actualHash == expectedPrefixHash;
      }
      var matches = false;
      await gateway.withLanDocument(target, (length, read) async {
        if (length != targetLength) return;
        final actualHash = (await sha256.bind(read(0, length)).first)
            .toString();
        matches = actualHash == expectedPrefixHash;
      });
      return matches;
    } on Exception {
      return false;
    }
  }

  Future<int?> _outputLength(String target) async {
    if (!PathMatcher.isContentUri(target)) {
      final stat = await localDownloadFile(target).stat();
      return stat.type == FileSystemEntityType.file ? stat.size : null;
    }
    if (!await gateway.documentPathExists(target)) return null;
    int? size;
    await gateway.withLanDocument(target, (length, _) async => size = length);
    return size;
  }

  // HLS output can have a different extension and length from the original.
  // A committed length always takes precedence over remote metadata.
  Future<DownloadOutputInfo?> inspectOutput(
    String target,
    String relativePath, {
    AsmrDownloadTaskSnapshot? task,
    bool requireLocal = false,
    int? plannedSize,
  }) async {
    final committed = fingerprints[task?.work.workKey]?[target]?.sizeBytes;
    final total = task?.fileTotalBytes[relativePath] ?? 0;
    final recorded = task?.fileDownloadedBytes[relativePath] ?? 0;
    int? expected = committed;
    if (expected == null && total > 0) expected = total;
    if (expected == null && recorded > 0) expected = recorded;
    if (expected == null && task?.actualOutputPaths[relativePath] == null) {
      // Older snapshots may have only the selected track tree.
      final planned =
          plannedSize ??
          (task == null
              ? null
              : _planner.findPlannedFile(task, relativePath)?.size);
      if (planned != null && planned > 0) expected = planned;
    }
    final local = requireLocal && PathMatcher.isContentUri(target)
        ? await gateway.resolveDocumentFileSystemPath(target)
        : target;
    if (local == null) return null;
    final length = await _outputLength(local);
    if (length == null) return null;
    final allowEmpty =
        !requireLocal &&
        remoteMediaTextExtensions.contains(
          path.extension(target).toLowerCase(),
        );
    return (
      path: local,
      length: length,
      valid:
          (length > 0 || allowEmpty) &&
          (expected == null || length == expected),
    );
  }

  Future<bool> outputPathExists(String outputPath) async {
    if (PathMatcher.isContentUri(outputPath)) {
      return _fileCacheGateway.documentPathExists(outputPath);
    }
    return localDownloadFile(outputPath).exists();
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
    AsmrDownloadTaskSnapshot? task,
    String? coverOutputPath,
    String? actualOutputPath,
  }) async {
    Future<bool> valid(String target) async {
      if (target.toLowerCase().endsWith('.json')) {
        return outputPathExists(target);
      }
      final output = await inspectOutput(
        target,
        item.relativePath,
        task: task,
        plannedSize: item.size,
      );
      return output?.valid == true;
    }

    if (item.isCover) {
      final cover = task?.coverOutputPath ?? coverOutputPath;
      if (cover != null) return valid(cover);
      for (final ext in {
        ?_planner.coverUrlExtension(item.url),
        '.jpg',
        '.png',
        '.webp',
        '.jpeg',
        '.gif',
      }) {
        if (await valid(
          _planner.joinFolderPath(
            workRootPath,
            'cover/${item.coverFileStem!}$ext',
          ),
        )) {
          return true;
        }
      }
      return false;
    }
    return valid(
      _planner.joinFolderPath(
        workRootPath,
        _planner.validatedDownloadRelativePath(
          task?.actualOutputPaths[item.relativePath] ??
              actualOutputPath ??
              item.relativePath,
        ),
      ),
    );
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

  Future<Set<String>> allowedPersistentStagingPaths(
    AsmrDownloadTaskSnapshot task,
    List<PlannedDownloadFile> plannedFiles,
  ) async {
    final allowed = <String>{};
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
        final staging = await persistentStagingFile(
          task.workRootPath,
          candidate,
        );
        allowed.add(
          _normalizedLocalScopePath(stripWindowsExtendedLocalPath(staging.path)),
        );
      }
    }
    return allowed;
  }

  static String _normalizedLocalScopePath(String value) {
    final normalized = path.normalize(
      path.absolute(stripWindowsExtendedLocalPath(value)),
    );
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static bool isPathWithinTaskScope(
    String value, {
    required String workRootPath,
    Set<String>? allowedStagingPaths,
  }) {
    final candidate = value.trim();
    if (candidate.isEmpty) return false;
    if (PathMatcher.isContentUri(workRootPath)) {
      if (PathMatcher.isContentUri(candidate)) {
        if (candidate.contains('::')) {
          return PathMatcher.isWithinOrEqual(candidate, workRootPath);
        }
        return _isSafDocumentWithinWorkRoot(candidate, workRootPath);
      }
      if (allowedStagingPaths != null && candidate.endsWith('.doujin.part')) {
        return allowedStagingPaths.contains(
          _normalizedLocalScopePath(candidate),
        );
      }
      return false;
    }
    if (PathMatcher.isContentUri(candidate)) return false;
    final normalizedRoot = path.normalize(
      path.absolute(stripWindowsExtendedLocalPath(workRootPath)),
    );
    final normalizedCandidate = path.normalize(
      path.absolute(stripWindowsExtendedLocalPath(candidate)),
    );
    if (path.equals(normalizedRoot, normalizedCandidate) ||
        path.isWithin(normalizedRoot, normalizedCandidate)) {
      return true;
    }
    if (allowedStagingPaths != null && candidate.endsWith('.doujin.part')) {
      return allowedStagingPaths.contains(_normalizedLocalScopePath(candidate));
    }
    return false;
  }

  static bool _isSafDocumentWithinWorkRoot(
    String candidate,
    String workRootPath,
  ) {
    final rootParts = workRootPath.split('::');
    final rootUri = Uri.tryParse(rootParts.first);
    final candidateUri = Uri.tryParse(candidate);
    if (rootUri == null ||
        candidateUri == null ||
        rootUri.scheme != 'content' ||
        candidateUri.scheme != 'content' ||
        rootUri.authority != candidateUri.authority) {
      return false;
    }
    final rootSegments = rootUri.pathSegments;
    final candidateSegments = candidateUri.pathSegments;
    if (rootSegments.length < 2 ||
        rootSegments[0] != 'tree' ||
        candidateSegments.length < 4 ||
        candidateSegments[0] != 'tree' ||
        candidateSegments[2] != 'document' ||
        rootSegments[1] != candidateSegments[1]) {
      return false;
    }
    final treeDocId = rootSegments[1].replaceAll('\\', '/');
    final candidateDocId = candidateSegments[3].replaceAll('\\', '/');
    final workRelative = rootParts.length > 1
        ? rootParts
              .sublist(1)
              .join('::')
              .replaceAll('\\', '/')
              .replaceAll(RegExp(r'^/+|/+$'), '')
        : '';
    final expectedPrefix = workRelative.isEmpty
        ? treeDocId
        : treeDocId.endsWith(':') || treeDocId.endsWith('/')
        ? '$treeDocId$workRelative'
        : '$treeDocId/$workRelative';
    if (candidateDocId == expectedPrefix) return true;
    final prefixWithSlash = expectedPrefix.endsWith('/') ||
            expectedPrefix.endsWith(':')
        ? expectedPrefix
        : '$expectedPrefix/';
    return candidateDocId.startsWith(prefixWithSlash);
  }

  Future<String?> completedAudioPath(
    AsmrDownloadTaskSnapshot task,
    String relativePath,
  ) async {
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
      final output = await inspectOutput(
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

  Future<bool> restoreTaskOwnership(
    PersistedDownloadTask snapshot, {
    required bool Function() isDisposed,
  }) async {
    final workKey = snapshot.task.work.workKey;
    final workRoot = snapshot.task.workRootPath;
    Set<String>? allowedStaging;
    Future<Set<String>> ensureAllowedStaging() async =>
        allowedStaging ??= await allowedPersistentStagingPaths(
          snapshot.task,
          _planner.collectTaskFiles(snapshot.task),
        );
    final ownedPaths = <String>{};
    for (final value in snapshot.createdOutputPaths) {
      if (isPathWithinTaskScope(value, workRootPath: workRoot)) {
        ownedPaths.add(value);
      } else if (value.trim().endsWith('.doujin.part') &&
          isPathWithinTaskScope(
            value,
            workRootPath: workRoot,
            allowedStagingPaths: await ensureAllowedStaging(),
          )) {
        ownedPaths.add(value);
      }
    }
    if (isDisposed()) return false;
    final ownedJson = <String, CreatedDownloadJsonDocument>{
      for (final entry in snapshot.createdJsonDocuments.entries)
        if (isPathWithinTaskScope(entry.key, workRootPath: workRoot) &&
            isPathWithinTaskScope(
              entry.value.location.basePath,
              workRootPath: workRoot,
            ))
          entry.key: entry.value,
    };
    fingerprints[workKey] = {
      for (final entry in snapshot.outputFingerprints.entries)
        if (isPathWithinTaskScope(entry.key, workRootPath: workRoot))
          entry.key: entry.value,
    };
    createdOutputPaths[workKey] = ownedPaths;
    createdJsonDocuments[workKey] = ownedJson;
    return true;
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

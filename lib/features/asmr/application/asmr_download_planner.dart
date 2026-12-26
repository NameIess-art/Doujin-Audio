import '../../../core/media/audio_detail_json_codec.dart';
import '../../../core/media/playback_media_reference.dart';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:flutter/foundation.dart';
import '../domain/asmr_download.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/path_display.dart';
import '../domain/asmr_models.dart';
import 'asmr_download_internal_models.dart';
import 'asmr_download_models.dart';
import 'asmr_api_service.dart';

class AsmrDownloadPlanner {
  const AsmrDownloadPlanner();

  Set<String> completedOwnersForOutputRoot(
    String workId,
    String workRootPath,
    Iterable<AsmrDownloadTaskSnapshot> tasks, {
    required Set<String> retainedWorkIds,
  }) {
    String normalizeRoot(String value) => PathMatcher.isContentUri(value)
        ? PathMatcher.normalize(value)
        : path.normalize(path.absolute(value));
    final root = normalizeRoot(workRootPath);
    final completedOwners = <String>{};
    for (final other in tasks) {
      if (other.work.workKey == workId) continue;
      final otherRoots = {
        other.workRootPath,
        joinFolderPath(other.destinationRoot, other.requestedWorkFolderName),
      };
      for (final otherRoot in otherRoots) {
        final normalizedOther = normalizeRoot(otherRoot);
        if (PathMatcher.isWithinOrEqual(root, normalizedOther) ||
            PathMatcher.isWithinOrEqual(normalizedOther, root)) {
          final otherId = other.work.workKey;
          if (other.status == AsmrDownloadTaskStatus.completed &&
              !retainedWorkIds.contains(otherId)) {
            completedOwners.add(otherId);
            continue;
          }
          // Paused tasks retain staging. In-flight removal must also finish
          // before another task can write into its output directory.
          throw FileSystemException(
            'Another download task owns this destination. '
            'Remove its task entry or choose another folder.',
            workRootPath,
          );
        }
      }
    }
    return completedOwners;
  }

  bool hasSameConfiguration(
    AsmrDownloadTaskSnapshot task, {
    required String workRootPath,
    required AsmrDownloadConflictPolicy conflictPolicy,
    required bool saveMetadata,
    required bool saveCover,
    required int automaticFileRetryCount,
    required List<PlannedDownloadFile> plannedFiles,
  }) =>
      PathMatcher.equalsNormalized(
        joinFolderPath(task.destinationRoot, task.requestedWorkFolderName),
        workRootPath,
      ) &&
      task.conflictPolicy == conflictPolicy &&
      task.saveMetadata == saveMetadata &&
      task.saveCover == saveCover &&
      task.automaticFileRetryCount == automaticFileRetryCount &&
      listEquals(
        collectTaskFiles(
          task,
        ).map((file) => (file.url, file.relativePath, file.size)).toList(),
        plannedFiles
            .map((file) => (file.url, file.relativePath, file.size))
            .toList(),
      );

  AsmrDownloadTaskSnapshot createQueuedTask({
    required AsmrWork work,
    required List<AsmrTrackFile> selectedRoots,
    required List<PlannedDownloadFile> plannedFiles,
    required String destinationRoot,
    required String workFolderName,
    required AsmrDownloadConflictPolicy conflictPolicy,
    required bool saveMetadata,
    required bool saveCover,
    required int automaticFileRetryCount,
  }) {
    final backupBytes = saveMetadata
        ? const AudioDetailJsonCodec()
              .encodeNew(
                buildBackupDetail(
                  work,
                  joinFolderPath(destinationRoot, workFolderName),
                ),
              )
              .length
        : 0;
    return AsmrDownloadTaskSnapshot(
      work: work,
      destinationRoot: destinationRoot,
      workFolderName: workFolderName,
      conflictPolicy: conflictPolicy,
      saveMetadata: saveMetadata,
      saveCover: saveCover,
      automaticFileRetryCount: automaticFileRetryCount,
      status: AsmrDownloadTaskStatus.idle,
      totalFiles: plannedFiles.length + (saveMetadata ? 1 : 0),
      completedFiles: 0,
      skippedFiles: 0,
      failedFiles: 0,
      totalBytes: plannedFiles.fold<int>(
        backupBytes,
        (sum, item) => sum + item.size,
      ),
      downloadedBytes: 0,
      startedAt: DateTime.now(),
      message: 'queued',
      fileTotalBytes: {
        for (final file in plannedFiles)
          if (!file.isCover) file.relativePath: file.size,
      },
      selectedRoots: selectedRoots,
    );
  }

  List<AsmrTrackFile> prepareDownloadTree(List<AsmrTrackFile> roots) =>
      japaneseAsmrContentRoots(roots).map((node) {
        final relativePath = PathDisplay.withoutJapaneseAsmrSiteFolder(
          node.relativePath,
        );
        final children = node.children.isEmpty
            ? node.children
            : prepareDownloadTree(node.children);
        if (relativePath == node.relativePath &&
            listEquals(children, node.children)) {
          return node;
        }
        return node.withChildren(children, relativePath: relativePath);
      }).toList(growable: false);

  List<PlannedDownloadFile> collectPlannedFiles(List<AsmrTrackFile> roots) {
    final result = <PlannedDownloadFile>[];
    for (final root in roots) {
      _collectPlannedFilesRecursively(root, result);
    }
    return result;
  }

  List<PlannedDownloadFile> collectTaskFiles(AsmrDownloadTaskSnapshot task) {
    final files = collectPlannedFiles(task.selectedRoots);
    final cover = task.saveCover ? plannedCoverFile(task.work) : null;
    if (cover != null && !hasRemoteCoverFile(files, cover)) {
      files.add(cover);
    }
    return files;
  }

  PlannedDownloadFile? findPlannedFile(
    AsmrDownloadTaskSnapshot task,
    String relativePath,
  ) {
    for (final file in collectTaskFiles(task)) {
      if (file.relativePath == relativePath) return file;
    }
    return null;
  }

  PlannedDownloadFile? plannedCoverFile(AsmrWork work) {
    final url = work.preferredCoverUrl.trim();
    if (url.isEmpty) return null;
    return PlannedDownloadFile.cover(
      url: url,
      relativePath: 'cover/cover.cover',
      coverFileStem: 'cover',
      maxBytes: 5 * 1024 * 1024,
    );
  }

  void _collectPlannedFilesRecursively(
    AsmrTrackFile node,
    List<PlannedDownloadFile> result,
  ) {
    if (node.isFolder) {
      if (node.children.isEmpty) {
        return;
      }
      for (final child in node.children) {
        _collectPlannedFilesRecursively(child, result);
      }
      return;
    }
    final url = downloadUrlFor(node);
    if (url == null || url.isEmpty) {
      return;
    }
    result.add(
      PlannedDownloadFile(
        url: url,
        relativePath: node.relativePath,
        size: node.size,
        mediaReference: node.streamUrl == null
            ? null
            : PlaybackMediaReference.parse(node.streamUrl!),
      ),
    );
  }

  String hlsOutputPath(String relativePath) =>
      '${path.posix.withoutExtension(validatedDownloadRelativePath(relativePath))}.m4a';

  String joinFolderPath(String basePath, String relativePath) {
    final normalizedRelative = validatedDownloadRelativePath(relativePath);
    if (PathMatcher.isContentUri(basePath)) {
      if (basePath.contains('::')) {
        final prefix = PathMatcher.trimRightSlash(basePath);
        return '$prefix/$normalizedRelative';
      }
      return '${PathMatcher.trimRightSlash(basePath)}::$normalizedRelative';
    }
    return resolveLocalPathWithin(basePath, normalizedRelative);
  }

  static final RegExp _windowsDrivePrefixPattern = RegExp(
    r'^[A-Za-z]:(?:$|/)',
  );
  static final RegExp _windowsReservedNamePattern = RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
    caseSensitive: false,
  );

  String validatedDownloadRelativePath(String relativePath) {
    final normalized = relativePath.trim().replaceAll('\\', '/');
    if (normalized.isEmpty ||
        path.posix.isAbsolute(normalized) ||
        path.windows.isAbsolute(normalized) ||
        normalized.startsWith('//') ||
        _windowsDrivePrefixPattern.hasMatch(normalized)) {
      throw FormatException('Invalid download path: $relativePath');
    }
    final segments = normalized.split('/');
    if (segments.any(
      (segment) => segment.isEmpty || segment == '.' || segment == '..',
    )) {
      throw FormatException('Invalid download path: $relativePath');
    }
    return segments.join('/');
  }

  String resolveLocalPathWithin(String basePath, String relativePath) {
    final normalizedRelative = localRelativePath(relativePath);
    final root = path.normalize(path.absolute(basePath));
    final target = path.normalize(
      path.absolute(
        path.join(root, normalizedRelative.replaceAll('/', path.separator)),
      ),
    );
    if (!path.isWithin(root, target)) {
      throw const FormatException('Download path escapes its destination.');
    }
    return target;
  }

  static const int kMaxWindowsSegmentLength = 120;
  static const int kMinWindowsSegmentLength = 28;
  static const int kSoftWindowsRelativePathBudget = 180;

  String localRelativePath(String relativePath) {
    final normalized = validatedDownloadRelativePath(relativePath);
    if (Platform.isWindows) {
      return windowsLocalRelativePath(normalized);
    }
    return posixLocalRelativePath(normalized);
  }

  /// Sanitizes FAT/FUSE-illegal characters and bounds UTF-8 segment lengths
  /// for non-Windows local filesystem paths (e.g., Android external storage).
  String posixLocalRelativePath(String relativePath) {
    final normalized = validatedDownloadRelativePath(relativePath);
    return normalized
        .split('/')
        .map((segment) {
          final safe = _sanitizeLocalSegment(segment);
          return truncateAsmrDownloadPathSegment(
            safe,
            maxCodeUnits: kMaxAsmrDownloadSegmentUtf8Bytes,
            maxUtf8Bytes: kMaxAsmrDownloadSegmentUtf8Bytes,
            hashInput: segment,
          );
        })
        .join('/');
  }

  /// Sanitizes and bounds a validated relative path for Windows NTFS/MAX_PATH
  /// safety while preserving prefix consistency across parent/child paths.
  String windowsLocalRelativePath(String relativePath) {
    final normalized = validatedDownloadRelativePath(relativePath);
    final mapped = <String>[];
    var usedLength = 0;
    for (final segment in normalized.split('/')) {
      var safe = _sanitizeLocalSegment(segment);
      if (_windowsReservedNamePattern.hasMatch(safe)) {
        safe = '_$safe';
      }
      final remaining = kSoftWindowsRelativePathBudget - usedLength;
      final segmentCap = remaining.clamp(
        kMinWindowsSegmentLength,
        kMaxWindowsSegmentLength,
      );
      final bounded = truncateAsmrDownloadPathSegment(
        safe,
        maxCodeUnits: segmentCap,
        hashInput: segment,
      );
      mapped.add(bounded);
      usedLength += bounded.length + 1;
    }
    return mapped.join('/');
  }

  static String _sanitizeLocalSegment(String segment) =>
      PathDisplay.safeFileName(
        segment,
        replacement: '_',
        collapseWhitespace: false,
        fallback: '_',
      );

  static const List<String> _coverExtensions = [
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
  ];

  String _outputCollisionKey(String relativePath) {
    final local = localRelativePath(relativePath);
    return Platform.isWindows ? local.toLowerCase() : local;
  }

  bool hasRemoteCoverFile(
    Iterable<PlannedDownloadFile> files,
    PlannedDownloadFile coverFile,
  ) {
    final stem = coverFile.coverFileStem;
    if (stem == null || stem.isEmpty) return false;
    final candidates = <String>{
      for (final extension in _coverExtensions)
        _outputCollisionKey('cover/$stem$extension'),
    };
    for (final file in files) {
      if (file.isCover) continue;
      final original = validatedDownloadRelativePath(file.relativePath);
      if (candidates.contains(_outputCollisionKey(original))) {
        return true;
      }
    }
    return false;
  }

  void validateLocalOutputs(
    List<PlannedDownloadFile> files, {
    required bool saveMetadata,
  }) {
    final owners = <String, String>{};
    final kinds = <String, bool>{};
    final registeredDirs = <String>{};
    void register(
      String original, {
      bool directory = false,
      bool generated = false,
      String? origin,
    }) {
      final output = _outputCollisionKey(original);
      final owner = generated ? 'generated:${origin ?? original}' : original;
      if (owners.containsKey(output) &&
          (!directory ||
              kinds[output] != directory ||
              owners[output] != owner)) {
        throw FormatException('Download output paths collide: $original');
      }
      owners[output] = owner;
      kinds[output] = directory;
    }

    if (saveMetadata) register(audioDetailDocumentName, generated: true);
    for (final file in files) {
      final original = validatedDownloadRelativePath(file.relativePath);
      // The generated metadata already owns this remote document name.
      if (saveMetadata && original.toLowerCase() == audioDetailDocumentName) {
        continue;
      }
      if (file.isCover && hasRemoteCoverFile(files, file)) {
        continue;
      }
      final segments = original.split('/');
      var prefix = '';
      for (var index = 0; index < segments.length - 1; index++) {
        prefix = index == 0 ? segments[0] : '$prefix/${segments[index]}';
        if (registeredDirs.add(prefix)) {
          register(prefix, directory: true);
        }
      }
      register(original);
      for (final suffix in const [
        '.doujin.part',
        '.doujin.part.etag',
        '.doujin.bak',
      ]) {
        register('$original$suffix', generated: true, origin: original);
      }
      if (file.mediaReference?.isHls == true &&
          hlsOutputPath(original) != original) {
        final hlsOutput = hlsOutputPath(original);
        register(hlsOutput, generated: true, origin: original);
        for (final suffix in const [
          '.doujin.part',
          '.doujin.part.etag',
          '.doujin.bak',
        ]) {
          register('$hlsOutput$suffix', generated: true, origin: original);
        }
      }
      if (file.isCover) {
        for (final extension in _coverExtensions) {
          final coverOutput = 'cover/${file.coverFileStem}$extension';
          register(coverOutput, generated: true);
          for (final suffix in const [
            '.doujin.part',
            '.doujin.part.etag',
            '.doujin.bak',
          ]) {
            register('$coverOutput$suffix', generated: true, origin: original);
          }
        }
      }
    }
  }

  AudioDetail buildBackupDetail(
    AsmrWork work,
    String workRootPath, {
    DlsiteMetadata? metadata,
  }) {
    final catalog = DlsiteMetadata(
      rjCode: work.rjCode,
      workTitle: work.title,
      circleName: work.circleName,
      voiceActors: work.voiceActors,
      tags: work.tags,
      releaseDate: work.releaseDate,
      duration: work.duration > Duration.zero ? work.duration : null,
      salesCount: work.dlCount > 0 ? work.dlCount : null,
      rating: work.rating > 0 ? work.rating.clamp(0, 5).toDouble() : null,
    );
    final resolved = metadata?.fillMissingFrom(catalog) ?? catalog;
    final now = DateTime.now();
    return AudioDetail(
      target: AudioDetailTarget.libraryRootFolder(workRootPath),
      rjCode: resolved.rjCode,
      workTitle: resolved.workTitle,
      circleName: resolved.circleName,
      voiceActors: resolved.voiceActors,
      tags: resolved.tags,
      releaseDate: resolved.releaseDate,
      duration: resolved.duration,
      salesCount: resolved.salesCount,
      rating: resolved.rating,
      listenStatus: work.listenStatus,
      userRating: work.userRating,
      reviewText: work.reviewText,
      reviewUpdatedAt:
          work.reviewUpdatedAt ?? (work.hasUserReview ? now : null),
      createdAt: now,
      updatedAt: now,
    ).normalizedForSave(now);
  }

  String? downloadUrlFor(AsmrTrackFile node) {
    final reference = node.streamUrl == null
        ? null
        : PlaybackMediaReference.parse(node.streamUrl!);
    if (reference?.isHls == true) return reference!.logicalUrl;
    final candidates = <String?>[
      if (<String?>[
        node.streamUrl,
        node.downloadUrl,
        node.lowQualityUrl,
      ].any(AsmrApiService.isOfficialMediaUrl))
        ...AsmrApiService.mediaDownloadUrlsForHash(node.hash),
      node.downloadUrl,
      node.streamUrl,
      node.lowQualityUrl,
    ];
    for (final candidate in candidates) {
      final value = candidate?.trim();
      if (value != null && value.isNotEmpty) {
        return value;
      }
    }
    return null;
  }

  String coverExtension(String url, String? mimeType) {
    final urlExtension = coverUrlExtension(url);
    if (urlExtension != null) return urlExtension;
    return switch (mimeType?.toLowerCase()) {
      'image/png' => '.png',
      'image/webp' => '.webp',
      'image/gif' => '.gif',
      'image/jpeg' || 'image/jpg' => '.jpg',
      _ => '.jpg',
    };
  }

  String? coverUrlExtension(String url) {
    final extension = path
        .extension(Uri.tryParse(url)?.path ?? '')
        .toLowerCase();
    return const <String>{
          '.jpg',
          '.jpeg',
          '.png',
          '.webp',
          '.gif',
        }.contains(extension)
        ? extension
        : null;
  }
}

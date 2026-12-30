import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as paths;
import 'package:path_provider/path_provider.dart';

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/playback_media_reference.dart';
import '../../../core/media/subtitle_parser.dart';
import '../../../core/media/work_text_document.dart';
import '../../../core/platform/app_platform.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../../core/translation/text_translation_service.dart';

export '../../../core/media/work_text_document.dart' hide prepareWorkText;

class WorkTextService {
  static const Duration defaultDirectoryCacheTtl = Duration(seconds: 60);
  static const int _maxRemoteDocumentBytes = 32 * 1024 * 1024;
  static const int _exportIsolateCharacterThreshold = 16 * 1024;
  static const int _exportLookupBatchSize = 256;

  WorkTextService({
    FileCachePlatformGateway? platformGateway,
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? temporaryDirectory,
    Future<List<CoverImageReference>> Function(String)? discoverImages,
    Future<List<CoverImageReference>> Function(String, {required bool refresh})?
    discoverImagesWithRefresh,
    bool combineWindowsLocalDiscovery = false,
    void Function(String folderPath)? onCombinedImagesRefreshed,
    Duration directoryCacheTtl = defaultDirectoryCacheTtl,
    DateTime Function()? clock,
    Future<String?> Function({
      required String dialogTitle,
      required String fileName,
    })?
    pickExportSavePath,
  }) : _platformGateway = platformGateway ?? FileCachePlatformGateway.instance,
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _discoverImages = discoverImages,
       _discoverImagesWithRefresh = discoverImagesWithRefresh,
       _combineWindowsLocalDiscovery = combineWindowsLocalDiscovery,
       _onCombinedImagesRefreshed = onCombinedImagesRefreshed,
       _directoryCacheTtl = directoryCacheTtl,
       _clock = clock ?? DateTime.now,
       _pickExportSavePath = pickExportSavePath;

  final FileCachePlatformGateway _platformGateway;
  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _temporaryDirectory;
  final Future<List<CoverImageReference>> Function(String)? _discoverImages;
  final Future<List<CoverImageReference>> Function(
    String, {
    required bool refresh,
  })?
  _discoverImagesWithRefresh;
  final bool _combineWindowsLocalDiscovery;
  final void Function(String folderPath)? _onCombinedImagesRefreshed;
  final Duration _directoryCacheTtl;
  final DateTime Function() _clock;
  final Future<String?> Function({
    required String dialogTitle,
    required String fileName,
  })?
  _pickExportSavePath;
  final _directoryFiles = <String, Future<List<WorkTextFile>>>{};
  final _textSnapshots = <String, List<WorkTextFile>>{};
  final _textSnapshotTimes = <String, DateTime>{};
  final _imageRequests = <String, Future<List<CoverImageReference>>>{};
  final _imageSnapshots = <String, List<CoverImageReference>>{};
  final _imageSnapshotTimes = <String, DateTime>{};
  final _combinedRequests =
      <
        String,
        Future<({List<WorkTextFile> texts, List<CoverImageReference> images})>
      >{};
  int _cacheGeneration = 0;
  bool _disposed = false;
  final _activeReads = <WorkTextReadRequest>{};

  Future<void> dispose() async {
    _disposed = true;
    for (final request in _activeReads.toList(growable: false)) {
      request.cancel();
    }
    await clearDirectoryCache();
  }

  String sourcePathForWorkImage(String folderPath, String displayPath) {
    final files = _imageSnapshots[PathMatcher.equivalenceKey(folderPath)];
    if (files != null) {
      for (final file in files) {
        if (file.displayPath == displayPath) return file.sourcePath;
      }
    }
    return displayPath;
  }

  Future<List<WorkTextFile>> findWorkTextFiles(String folderPath) =>
      _findWorkTexts(folderPath);

  List<WorkTextFile>? resolvedWorkTextFiles(String folderPath) =>
      _textSnapshots[PathMatcher.equivalenceKey(folderPath)];

  List<CoverImageReference>? resolvedWorkImageFiles(String folderPath) =>
      _imageSnapshots[PathMatcher.equivalenceKey(folderPath)];

  Future<List<WorkTextFile>> refreshWorkTextFiles(String folderPath) =>
      _findWorkTexts(folderPath, refresh: true);

  Future<List<WorkTextFile>> _findWorkTexts(
    String folderPath, {
    bool refresh = false,
  }) => _findDirectoryFiles(
    folderPath: folderPath,
    requests: _directoryFiles,
    snapshots: _textSnapshots,
    snapshotTimes: _textSnapshotTimes,
    discover: _discoverWorkTextFiles,
    refresh: refresh,
  );

  Future<List<CoverImageReference>> findWorkImageFiles(String folderPath) =>
      _findWorkImages(folderPath);

  Future<List<CoverImageReference>> refreshWorkImageFiles(String folderPath) =>
      _findWorkImages(folderPath, refresh: true);

  Future<List<CoverImageReference>> _findWorkImages(
    String folderPath, {
    bool refresh = false,
  }) => _findDirectoryFiles(
    folderPath: folderPath,
    requests: _imageRequests,
    snapshots: _imageSnapshots,
    snapshotTimes: _imageSnapshotTimes,
    discover: (folder) =>
        _discoverImagesWithRefresh?.call(folder, refresh: refresh) ??
        _discoverImages?.call(folder) ??
        _platformGateway.discoverRootImages(path: folder, rootFolder: folder),
    refresh: refresh,
  );

  bool canCombineWorkFiles(String folderPath) =>
      _canUseCombinedWindowsDiscovery(folderPath);

  /// Import must not publish stale cached files after a failed discovery.
  Future<({List<WorkTextFile> texts, List<CoverImageReference> images})>
  prepareWorkFiles(
    String folderPath, {
    List<Map<String, Object?>>? sources,
  }) async {
    if (_disposed) throw StateError('WorkTextService is disposed.');
    if (_canUseCombinedWindowsDiscovery(folderPath)) {
      final files = await _platformGateway.discoverWindowsWorkFiles(
        folderPath,
        strict: true,
      );
      return (texts: _parseWorkTextFiles(files.texts), images: files.images);
    }
    if (sources != null) {
      final texts = <WorkTextFile>[];
      final images = <CoverImageReference>[];
      for (final row in sources) {
        if (row['isWorkText'] == true) {
          final relative = row['relativePath'] as String;
          texts.add(
            WorkTextFile(
              name: row['displayName'] as String,
              relativePath: relative,
              path: row['path'] as String,
              fileSizeBytes: row['sizeBytes'] as int?,
            ),
          );
        }
        if (row['isImage'] == true) {
          final source = row['path'] as String;
          images.add(
            CoverImageReference(
              displayPath: source,
              sourcePath: source,
              fileSizeBytes: row['sizeBytes'] as int?,
            ),
          );
        }
      }
      return (texts: texts, images: images);
    }
    final texts = _discoverWorkTextFiles(folderPath);
    final images =
        _discoverImagesWithRefresh?.call(folderPath, refresh: true) ??
        _discoverImages?.call(folderPath) ??
        _platformGateway.discoverRootImages(
          path: folderPath,
          rootFolder: folderPath,
        );
    final result = await (texts, images).wait;
    return (texts: result.$1, images: result.$2);
  }

  Future<List<Map<String, Object?>>> prepareWorkSourcePaths(
    String folderPath,
  ) => _platformGateway.discoverWorkSourcePaths(folderPath);

  Future<bool> hasTrackSubtitleForPreparation(
    String trackPath,
    String groupKey,
  ) async {
    final subtitles = await _platformGateway.listTrackSubtitles(
      trackPath: trackPath,
      groupKey: groupKey,
    );
    return subtitles.any((item) => !isTranslatedSubtitleFile(item.name));
  }

  bool _canUseCombinedWindowsDiscovery(String folderPath) {
    if (!Platform.isWindows ||
        defaultTargetPlatform != TargetPlatform.windows ||
        folderPath.trim().isEmpty ||
        PathMatcher.isContentUri(folderPath) ||
        PathMatcher.isRemoteUri(folderPath)) {
      return false;
    }
    if (!identical(_platformGateway, FileCachePlatformGateway.instance)) {
      return false;
    }
    if (_discoverImages != null) return false;
    return _discoverImagesWithRefresh == null || _combineWindowsLocalDiscovery;
  }

  /// Discovers both work text files and work image references together.
  /// On Windows local folders, uses a single recursive filesystem traversal in
  /// one background isolate; on Android or custom test harnesses, runs the
  /// existing independent discovery methods concurrently.
  Future<({List<WorkTextFile>? texts, List<CoverImageReference>? images})>
  findWorkFiles(String folderPath, {bool refresh = false}) async {
    if (_disposed) {
      throw StateError('WorkTextService is disposed.');
    }
    if (folderPath.trim().isEmpty) {
      return (
        texts: const <WorkTextFile>[],
        images: const <CoverImageReference>[],
      );
    }
    if (_canUseCombinedWindowsDiscovery(folderPath)) {
      final key = PathMatcher.equivalenceKey(folderPath);
      final cachedTexts = _textSnapshots[key];
      final cachedImages = _imageSnapshots[key];
      final textTime = _textSnapshotTimes[key];
      final imageTime = _imageSnapshotTimes[key];
      final now = _clock();
      final textsFresh =
          cachedTexts != null &&
          textTime != null &&
          now.difference(textTime) < _directoryCacheTtl;
      final imagesFresh =
          cachedImages != null &&
          imageTime != null &&
          now.difference(imageTime) < _directoryCacheTtl;
      if (!refresh && textsFresh && imagesFresh) {
        return (texts: cachedTexts, images: cachedImages);
      }
      final existing = _combinedRequests[key];
      if (existing != null) {
        try {
          final result = await existing;
          if (refresh) _onCombinedImagesRefreshed?.call(folderPath);
          return (texts: result.texts, images: result.images);
        } catch (_) {
          return (texts: cachedTexts, images: cachedImages);
        }
      }
      final generation = _cacheGeneration;
      late final Future<
        ({List<WorkTextFile> texts, List<CoverImageReference> images})
      >
      request;
      request =
          (() async {
            final discovered = await _platformGateway.discoverWindowsWorkFiles(
              folderPath,
            );
            final discoveredTexts = _parseWorkTextFiles(discovered.texts);
            final texts =
                cachedTexts != null && listEquals(cachedTexts, discoveredTexts)
                ? cachedTexts
                : List<WorkTextFile>.unmodifiable(discoveredTexts);
            final images =
                cachedImages != null &&
                    listEquals(cachedImages, discovered.images)
                ? cachedImages
                : List<CoverImageReference>.unmodifiable(discovered.images);
            if (generation == _cacheGeneration &&
                identical(_combinedRequests[key], request)) {
              final stamp = _clock();
              _textSnapshots[key] = texts;
              _textSnapshotTimes[key] = stamp;
              _imageSnapshots[key] = images;
              _imageSnapshotTimes[key] = stamp;
            }
            return (texts: texts, images: images);
          })().whenComplete(() {
            if (!identical(_combinedRequests[key], request)) return;
            _combinedRequests.remove(key);
            if (_textSnapshots.length > 32) {
              final evictedKey = _textSnapshots.keys.first;
              _textSnapshots.remove(evictedKey);
              _textSnapshotTimes.remove(evictedKey);
            }
            if (_imageSnapshots.length > 32) {
              final evictedKey = _imageSnapshots.keys.first;
              _imageSnapshots.remove(evictedKey);
              _imageSnapshotTimes.remove(evictedKey);
            }
          });
      _combinedRequests[key] = request;
      try {
        final result = await request;
        if (refresh) _onCombinedImagesRefreshed?.call(folderPath);
        return (texts: result.texts, images: result.images);
      } catch (error, stackTrace) {
        AppLogService.warning(
          'discover_local_directory_failed',
          error: error,
          stackTrace: stackTrace,
        );
        return (texts: cachedTexts, images: cachedImages);
      }
    }

    List<WorkTextFile>? texts;
    List<CoverImageReference>? images;
    await Future.wait<void>([
      () async {
        try {
          texts = refresh
              ? await refreshWorkTextFiles(folderPath)
              : await findWorkTextFiles(folderPath);
        } catch (_) {
          // Keep indexed audio and image files available if text discovery fails.
        }
      }(),
      () async {
        try {
          images = refresh
              ? await refreshWorkImageFiles(folderPath)
              : await findWorkImageFiles(folderPath);
        } catch (_) {
          // Keep indexed audio and text files available if image discovery fails.
        }
      }(),
    ]);
    return (texts: texts, images: images);
  }

  Future<void> clearDirectoryCache() async {
    _cacheGeneration++;
    _directoryFiles.clear();
    _imageRequests.clear();
    _combinedRequests.clear();
    _textSnapshots.clear();
    _textSnapshotTimes.clear();
    _imageSnapshots.clear();
    _imageSnapshotTimes.clear();
  }

  Future<List<T>> _findDirectoryFiles<T>({
    required String folderPath,
    required Map<String, Future<List<T>>> requests,
    required Map<String, List<T>> snapshots,
    required Map<String, DateTime> snapshotTimes,
    required Future<List<T>> Function(String) discover,
    bool refresh = false,
  }) {
    if (_disposed) {
      return Future.error(StateError('WorkTextService is disposed.'));
    }
    if (folderPath.trim().isEmpty) return Future.value(const []);
    final key = PathMatcher.equivalenceKey(folderPath);
    final cached = snapshots[key];
    final cachedAt = snapshotTimes[key];
    final isFresh =
        cached != null &&
        cachedAt != null &&
        _clock().difference(cachedAt) < _directoryCacheTtl;
    if (!refresh && isFresh) return Future.value(cached);
    final pending = requests[key];
    if (pending != null) return pending;
    final generation = _cacheGeneration;
    late final Future<List<T>> request;
    request =
        (() async {
          try {
            final discovered = await discover(folderPath);
            // Directory indexes use snapshot identity. Keep it stable when a
            // real refresh finds the same files, including an empty folder.
            final files = cached != null && listEquals(cached, discovered)
                ? cached
                : List<T>.unmodifiable(discovered);
            if (generation == _cacheGeneration &&
                identical(requests[key], request)) {
              snapshots[key] = files;
              snapshotTimes[key] = _clock();
            }
            return files;
          } catch (error, stackTrace) {
            AppLogService.warning(
              'discover_local_directory_failed',
              error: error,
              stackTrace: stackTrace,
            );
            if (cached != null) return cached;
            Error.throwWithStackTrace(error, stackTrace);
          }
        })().whenComplete(() {
          if (!identical(requests[key], request)) return;
          requests.remove(key);
          if (snapshots.length > 32) {
            final evictedKey = snapshots.keys.first;
            snapshots.remove(evictedKey);
            snapshotTimes.remove(evictedKey);
          }
        });
    requests[key] = request;
    return request;
  }

  Future<List<WorkTextFile>> _discoverWorkTextFiles(
    String workFolderPath,
  ) async {
    final rawList = await _platformGateway.discoverWorkTexts(workFolderPath);
    return _parseWorkTextFiles(rawList);
  }

  static List<WorkTextFile> _parseWorkTextFiles(
    List<Map<String, String>> rawList,
  ) {
    return rawList
        .map((map) {
          return WorkTextFile(
            name: map['name'] ?? '',
            relativePath: map['relativePath'] ?? '',
            path: map['path'] ?? '',
            fileSizeBytes: int.tryParse(map['fileSizeBytes'] ?? ''),
          );
        })
        .where((f) => f.name.isNotEmpty && f.path.isNotEmpty)
        .toList(growable: false);
  }

  Future<({String text, WorkTextEncoding encoding})> readDecodedText(
    WorkTextFile file, {
    WorkTextEncoding? encodingOverride,
    WorkTextReadRequest? request,
  }) async {
    final bytes = await readDocumentBytes(file, request: request);
    _checkReadActive(request);
    if (bytes == null) {
      return (text: '', encoding: encodingOverride ?? WorkTextEncoding.utf8);
    }
    return decodeWorkText(bytes, overrideEncoding: encodingOverride);
  }

  Future<PreparedWorkText> readPreparedDocument(
    WorkTextFile file, {
    WorkTextEncoding? encodingOverride,
    WorkTextReadRequest? request,
  }) async {
    if (file.isPdf) throw ArgumentError('PDF uses readDocumentBytes.');
    final bytes = await readDocumentBytes(file, request: request);
    _checkReadActive(request);
    final prepared = await prepareDocument(
      bytes ?? Uint8List(0),
      type: file.docType,
      encodingOverride: encodingOverride,
    );
    _checkReadActive(request);
    return prepared;
  }

  Future<PreparedWorkText> prepareDocument(
    Uint8List bytes, {
    required WorkDocType type,
    WorkTextEncoding? encodingOverride,
  }) {
    final request = (bytes, type, encodingOverride);
    return bytes.length >= 64 * 1024
        ? compute(
            prepareWorkText,
            request,
            debugLabel: 'work_document_prepare',
          )
        : Future.value(prepareWorkText(request));
  }

  void _checkReadActive(WorkTextReadRequest? request) {
    if (_disposed || request?.cancelled == true) {
      throw const WorkTextReadCancelled();
    }
  }

  Future<Uint8List?> readDocumentBytes(
    WorkTextFile file, {
    WorkTextReadRequest? request,
  }) async {
    final active = request ?? WorkTextReadRequest();
    _checkReadActive(active);
    _activeReads.add(active);
    try {
      final bytes = await _readDocumentBytes(file, active);
      _checkReadActive(active);
      return bytes;
    } finally {
      _activeReads.remove(active);
    }
  }

  Future<Uint8List?> _readDocumentBytes(
    WorkTextFile file,
    WorkTextReadRequest active,
  ) async {
    final filePath = file.path.trim();
    if (filePath.startsWith('http://') || filePath.startsWith('https://')) {
      return _readRemoteDocument(file, active, (response) async {
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      });
    }
    return _platformGateway.readDocumentBytes(file.path);
  }

  Future<WorkPdfSource> openPdfSource(
    WorkTextFile file, {
    required WorkTextReadRequest request,
  }) async {
    _checkReadActive(request);
    final path = file.path.trim();
    final uri = Uri.tryParse(path);
    final remote = uri?.scheme == 'http' || uri?.scheme == 'https';
    final saf = uri?.scheme == 'content';
    if (!remote && !saf) return WorkPdfSource(path);

    _activeReads.add(request);
    WorkPdfSource? source;
    try {
      final cache = await _temporaryDirectory();
      _checkReadActive(request);
      final scratch = await cache.createTemp('doujin_work_pdf_');
      final destination = File(paths.join(scratch.path, 'document.pdf'));
      source = WorkPdfSource(destination.path, scratch: scratch);
      _checkReadActive(request);
      if (remote) {
        await _readRemoteDocument(file, request, (response) async {
          final output = await destination.open(mode: FileMode.write);
          try {
            await for (final chunk in response) {
              await output.writeFrom(chunk);
            }
          } finally {
            await output.close();
          }
        });
      } else {
        request.abort = () {
          unawaited(_platformGateway.cancelWorkPdf(destination.path));
        };
        final staged = await _platformGateway.stageWorkPdf(
          path,
          destination.path,
        );
        _checkReadActive(request);
        if (!staged) {
          throw FileSystemException('Could not read PDF document', path);
        }
      }
      _checkReadActive(request);
      return source;
    } catch (_) {
      await source?.release();
      rethrow;
    } finally {
      request.abort = null;
      _activeReads.remove(request);
    }
  }

  Future<T> _readRemoteDocument<T>(
    WorkTextFile file,
    WorkTextReadRequest active,
    Future<T> Function(Stream<List<int>>) read,
  ) async {
    final filePath = file.path.trim();
    final client = _httpClientFactory();
    active.abort = () => client.close(force: true);
    try {
      try {
        client.connectionTimeout = const Duration(seconds: 15);
      } catch (_) {
        // Timeout configuration is optional for custom test clients.
      }
      Object? lastError;
      for (final url in <String>{filePath, ...file.fallbackUrls}) {
        _checkReadActive(active);
        final uri = Uri.tryParse(url);
        if (uri == null || !uri.hasScheme || uri.host.isEmpty) continue;
        HttpClientRequest? request;
        try {
          request = await client
              .getUrl(uri)
              .timeout(const Duration(seconds: 15));
          for (final header in PlaybackMediaReference.requestHeadersForUri(
            uri,
          ).entries) {
            request.headers.set(header.key, header.value);
          }
          _checkReadActive(active);
          final response = await request.close().timeout(
            const Duration(seconds: 15),
          );
          _checkReadActive(active);
          if (response.statusCode < 200 || response.statusCode >= 300) {
            lastError = HttpException(
              'Document request failed (${response.statusCode}).',
              uri: uri,
            );
            await response.listen(null).cancel();
            continue;
          }
          if (response.contentLength > _maxRemoteDocumentBytes) {
            await response.listen(null).cancel();
            throw const WorkTextDocumentTooLarge(_maxRemoteDocumentBytes);
          }
          return await read(_boundedRemoteDocument(response, active));
        } catch (error) {
          request?.abort(error);
          _checkReadActive(active);
          lastError = error;
        }
      }
      throw lastError ??
          HttpException('No valid document URL.', uri: Uri.parse(filePath));
    } on WorkTextReadCancelled {
      rethrow;
    } catch (error, stackTrace) {
      AppLogService.warning(
        'read_remote_document_failed',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } finally {
      active.abort = null;
      client.close(force: true);
    }
  }

  Future<BilingualExportResult> exportBilingualDocument({
    required PreparedWorkText document,
    required String sourceFileName,
    required String targetLanguage,
    required TextTranslationService translator,
    required String dialogTitle,
  }) async {
    final blocks = <String>[
      if (document.textBlocks.isNotEmpty)
        ...document.textBlocks
      else
        for (final node in document.markdownNodes) node.textContent,
    ];
    final hasNonEmptyBlock = blocks.any((block) => block.trim().isNotEmpty);
    if (!hasNonEmptyBlock) {
      return const BilingualExportResult(
        status: BilingualExportStatus.empty,
        translatedSegments: 0,
        eligibleSegments: 0,
      );
    }

    final segmentLimit = translator.segmentLimitForScene(
      TextTranslationScene.script,
    );
    final totalChars = blocks.fold<int>(0, (sum, block) => sum + block.length);
    final prepared = totalChars >= _exportIsolateCharacterThreshold
        ? await Isolate.run(
            () => _segmentBlocksForBilingualExport(blocks, segmentLimit),
          )
        : _segmentBlocksForBilingualExport(blocks, segmentLimit);
    if (prepared.segments.isEmpty) {
      return const BilingualExportResult(
        status: BilingualExportStatus.empty,
        translatedSegments: 0,
        eligibleSegments: 0,
      );
    }

    final translations = <String, String>{};
    final eligibleUnique = prepared.eligibleUnique;
    for (
      var start = 0;
      start < eligibleUnique.length;
      start += _exportLookupBatchSize
    ) {
      final end = start + _exportLookupBatchSize < eligibleUnique.length
          ? start + _exportLookupBatchSize
          : eligibleUnique.length;
      final batch = eligibleUnique.sublist(start, end);
      final hits = await translator.lookupCachedInScene(
        batch,
        targetLanguage,
        scene: TextTranslationScene.script,
      );
      translations.addAll(hits);
    }

    var translatedCount = 0;
    for (final segment in prepared.segments) {
      if (!canTranslateText(segment)) continue;
      final orig = segment.trimRight();
      if (orig.isEmpty) continue;
      final translated = translations[segment]?.trim();
      if (translated != null &&
          translated.isNotEmpty &&
          translated != orig.trim()) {
        translatedCount++;
      }
    }
    if (translatedCount == 0) {
      return BilingualExportResult(
        status: BilingualExportStatus.noTranslations,
        translatedSegments: 0,
        eligibleSegments: prepared.eligibleCount,
      );
    }

    final outputName =
        '${paths.basenameWithoutExtension(sourceFileName)}.bilingual.txt';

    Stream<List<int>> encodedChunks() async* {
      const targetChunkChars = 32 * 1024;
      final chunk = StringBuffer();
      var wroteAny = false;
      for (final segment in prepared.segments) {
        final orig = segment.trimRight();
        if (orig.isEmpty) continue;
        if (wroteAny) {
          chunk.write('\n\n');
        }
        chunk.write(orig);
        final translated = translations[segment]?.trim();
        if (translated != null &&
            translated.isNotEmpty &&
            translated != orig.trim()) {
          chunk
            ..write('\n')
            ..write(translated);
        }
        wroteAny = true;
        if (chunk.length >= targetChunkChars) {
          yield utf8.encode(chunk.toString());
          chunk.clear();
        }
      }
      if (chunk.isNotEmpty) {
        yield utf8.encode(chunk.toString());
      }
    }

    Future<void> writeStreamed(File targetFile) async {
      final sink = targetFile.openWrite();
      try {
        await sink.addStream(encodedChunks());
        await sink.flush();
      } finally {
        await sink.close();
      }
    }

    Future<void> writeStreamedAtomically(File destination) async {
      final parent = destination.parent;
      await parent.create(recursive: true);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final tempFile = File('${destination.path}.export.$stamp.part');
      try {
        await writeStreamed(tempFile);
        // Same-directory rename uses MoveFileExW(MOVEFILE_REPLACE_EXISTING) on
        // Windows and rename(2) on POSIX, atomically replacing any existing
        // destination without moving the original file away first.
        await tempFile.rename(destination.path);
      } catch (_) {
        if (await tempFile.exists()) {
          try {
            await tempFile.delete();
          } on FileSystemException {
            // Best-effort cleanup of partial export staging file.
          }
        }
        rethrow;
      }
    }

    String? savedPath;
    if (AppPlatform.isAndroid) {
      final tempRoot = await _temporaryDirectory();
      final tempDir = await tempRoot.createTemp('bilingual-export-');
      try {
        final tempFile = File(paths.join(tempDir.path, outputName));
        await writeStreamed(tempFile);
        savedPath = await _platformGateway.exportFile(
          sourcePath: tempFile.path,
          fileName: outputName,
          mimeType: 'text/plain',
        );
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    } else {
      // Resolve the user's destination before writing to disk so canceling the
      // save dialog avoids creating or streaming output unnecessarily.
      savedPath = _pickExportSavePath != null
          ? await _pickExportSavePath(
              dialogTitle: dialogTitle,
              fileName: outputName,
            )
          : await FilePicker.saveFile(
              dialogTitle: dialogTitle,
              fileName: outputName,
              type: FileType.custom,
              allowedExtensions: const ['txt'],
              lockParentWindow: true,
            );
      if (savedPath != null && savedPath.isNotEmpty) {
        await writeStreamedAtomically(File(savedPath));
      }
    }

    if (savedPath == null || savedPath.isEmpty) {
      return BilingualExportResult(
        status: BilingualExportStatus.cancelled,
        translatedSegments: translatedCount,
        eligibleSegments: prepared.eligibleCount,
      );
    }

    final status = translatedCount < prepared.eligibleCount
        ? BilingualExportStatus.partial
        : BilingualExportStatus.exported;
    return BilingualExportResult(
      status: status,
      savedPath: savedPath,
      translatedSegments: translatedCount,
      eligibleSegments: prepared.eligibleCount,
    );
  }

  Stream<List<int>> _boundedRemoteDocument(
    HttpClientResponse response,
    WorkTextReadRequest active,
  ) async* {
    var received = 0;
    await for (final chunk in response.timeout(const Duration(seconds: 30))) {
      _checkReadActive(active);
      received += chunk.length;
      if (received > _maxRemoteDocumentBytes) {
        throw const WorkTextDocumentTooLarge(_maxRemoteDocumentBytes);
      }
      yield chunk;
    }
  }
}

enum BilingualExportStatus {
  exported,
  partial,
  noTranslations,
  cancelled,
  empty,
}

@immutable
final class BilingualExportResult {
  const BilingualExportResult({
    required this.status,
    required this.translatedSegments,
    required this.eligibleSegments,
    this.savedPath,
  });

  final BilingualExportStatus status;
  final int translatedSegments;
  final int eligibleSegments;
  final String? savedPath;
}

({List<String> segments, List<String> eligibleUnique, int eligibleCount})
_segmentBlocksForBilingualExport(List<String> blocks, int segmentLimit) {
  final segments = <String>[];
  final eligibleUnique = <String>{};
  var eligibleCount = 0;
  for (final block in blocks) {
    if (block.trim().isEmpty) continue;
    for (final segment in textTranslationSegments(
      block,
      maxCharacters: segmentLimit,
    )) {
      if (segment.trimRight().isEmpty) continue;
      segments.add(segment);
      if (canTranslateText(segment)) {
        eligibleCount++;
        eligibleUnique.add(segment);
      }
    }
  }
  return (
    segments: segments,
    eligibleUnique: eligibleUnique.toList(growable: false),
    eligibleCount: eligibleCount,
  );
}

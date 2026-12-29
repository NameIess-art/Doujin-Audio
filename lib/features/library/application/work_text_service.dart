import 'dart:async';
import 'dart:io';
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
  }) : _platformGateway = platformGateway ?? FileCachePlatformGateway.instance,
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _discoverImages = discoverImages,
       _discoverImagesWithRefresh = discoverImagesWithRefresh,
       _combineWindowsLocalDiscovery = combineWindowsLocalDiscovery,
       _onCombinedImagesRefreshed = onCombinedImagesRefreshed,
       _directoryCacheTtl = directoryCacheTtl,
       _clock = clock ?? DateTime.now;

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

  Future<String?> exportBilingualDocument({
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
    final segmentLimit = translator.segmentLimitForScene(
      TextTranslationScene.script,
    );
    final segmentsByBlock = <List<String>>[
      for (final block in blocks)
        if (block.trim().isNotEmpty)
          textTranslationSegments(block, maxCharacters: segmentLimit),
    ];
    if (segmentsByBlock.isEmpty) return null;

    final allSegments = <String>{
      for (final segments in segmentsByBlock) ...segments,
    };
    final translations = await translator.lookupCachedInScene(
      allSegments,
      targetLanguage,
      scene: TextTranslationScene.script,
    );

    final buffer = StringBuffer();
    for (final segments in segmentsByBlock) {
      for (final segment in segments) {
        final orig = segment.trimRight();
        if (orig.isEmpty) continue;
        buffer.writeln(orig);
        final translated = translations[segment]?.trim();
        if (translated != null &&
            translated.isNotEmpty &&
            translated != orig.trim()) {
          buffer.writeln(translated);
        }
        buffer.writeln();
      }
    }
    final content = buffer.toString().trimRight();
    if (content.isEmpty) return null;

    final outputName =
        '${paths.basenameWithoutExtension(sourceFileName)}.bilingual.txt';
    if (AppPlatform.isAndroid) {
      final tempRoot = await _temporaryDirectory();
      final tempDir = await tempRoot.createTemp('bilingual-export-');
      try {
        final tempFile = File(paths.join(tempDir.path, outputName));
        await tempFile.writeAsString(content, flush: true);
        return await _platformGateway.exportFile(
          sourcePath: tempFile.path,
          fileName: outputName,
          mimeType: 'text/plain',
        );
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    }
    final saved = await FilePicker.saveFile(
      dialogTitle: dialogTitle,
      fileName: outputName,
      type: FileType.custom,
      allowedExtensions: const ['txt'],
      lockParentWindow: true,
    );
    if (saved == null || saved.isEmpty) return null;
    await File(saved).writeAsString(content, flush: true);
    return saved;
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

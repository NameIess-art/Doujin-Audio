import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'library_scan_wire_models.dart';
import 'native_folder_scan_client.dart';
import '../logging/app_log_service.dart';
import '../media/media_file_support.dart';
import '../errors/native_result.dart';
import '../media/path_display.dart';
import '../media/subtitle_parser.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';
import 'windows_desktop_service.dart';
import 'windows_media_tools.dart';

typedef PrimarySubtitleRevision = ({String? sourcePath, String? revision});

class CoverImageReference {
  const CoverImageReference({
    required this.displayPath,
    required this.sourcePath,
    this.fileSizeBytes,
  });

  final String displayPath;
  final String sourcePath;
  final int? fileSizeBytes;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CoverImageReference &&
          displayPath == other.displayPath &&
          sourcePath == other.sourcePath &&
          fileSizeBytes == other.fileSizeBytes;

  @override
  int get hashCode => Object.hash(displayPath, sourcePath, fileSizeBytes);

  static CoverImageReference? fromPlatformValue(Object? value) {
    if (value is String) {
      final path = value.trim();
      return path.isEmpty
          ? null
          : CoverImageReference(displayPath: path, sourcePath: path);
    }
    if (value is! Map) return null;
    final path = value['path']?.toString().trim() ?? '';
    final sourcePath = value['sourcePath']?.toString().trim() ?? '';
    if (path.isEmpty) return null;
    return CoverImageReference(
      displayPath: path,
      sourcePath: sourcePath.isEmpty ? path : sourcePath,
      fileSizeBytes: int.tryParse(value['fileSizeBytes']?.toString() ?? ''),
    );
  }
}

class StorageUsagePlatformSnapshot {
  const StorageUsagePlatformSnapshot({
    required this.totalBytes,
    required this.availableBytes,
    this.storageRoots = const <String>[],
    this.noLocalDrives = false,
  });

  final int totalBytes;
  final int availableBytes;
  final List<String> storageRoots;
  final bool noLocalDrives;
}

class PersistedUriPermissionReconcileResult {
  const PersistedUriPermissionReconcileResult({
    required this.retainedCount,
    required this.releasedCount,
    required this.failedUris,
  });

  final int retainedCount;
  final int releasedCount;
  final List<String> failedUris;
}

class FileCachePlatformGateway {
  FileCachePlatformGateway({
    MethodChannel? channel,
    EventChannel? scanEvents,
    bool Function()? isAndroid,
    bool Function()? isWindows,
  }) : _client = PlatformMethodClient(
         channel ?? const MethodChannel(FileCacheChannel.name),
       ),
       _scanEvents =
           scanEvents ?? const EventChannel(FileCacheChannel.scanEvents),
       _isAndroid =
           isAndroid ??
           (() =>
               isWindows == null &&
               (Platform.isAndroid ||
                   (!kIsWeb &&
                       defaultTargetPlatform == TargetPlatform.android))),
       _isWindows =
           isWindows ??
           (() =>
               isAndroid == null &&
               !kIsWeb &&
               defaultTargetPlatform == TargetPlatform.windows);

  static final FileCachePlatformGateway instance = FileCachePlatformGateway();

  final PlatformMethodClient _client;
  final EventChannel _scanEvents;
  final bool Function() _isAndroid;
  final bool Function() _isWindows;

  void _logOptionalFailure<T>(String method, NativeResult<T> result) {
    if (result case NativeFailure<T>(
      :final code,
      :final message,
      :final details,
    )) {
      AppLogService.warning(
        'optional_native_file_operation_failed',
        error: <String, Object?>{
          'method': method,
          'code': code,
          'message': message,
          'details': details,
        },
      );
    }
  }

  late final NativeFolderScanClient _folderScans = NativeFolderScanClient(
    client: _client,
    events: _scanEvents,
  );

  Future<NativeScanResult> scanFolder(String folderPath) async {
    if (!_isAndroid()) return NativeScanResult.notSupported();
    final streamedScan = await _folderScans.scan(folderPath);
    if (streamedScan.ok || !streamedScan.notSupported) return streamedScan;
    return _scanFolderLegacy(folderPath);
  }

  Future<NativeScanResult> scanFolderChunked(
    String folderPath,
    FutureOr<bool> Function(FolderScanChunk chunk) onChunk, {
    FutureOr<void> Function(FolderScanSessionEvent event)? onProgress,
  }) async {
    if (!_isAndroid()) return NativeScanResult.notSupported();
    final streamedScan = await _folderScans.scanChunked(
      folderPath,
      onChunk,
      onProgress: onProgress,
    );
    if (streamedScan.ok || !streamedScan.notSupported) return streamedScan;
    return NativeScanResult.notSupported();
  }

  Future<T?> _invokeAndroid<T>(
    String method, {
    Map<String, Object?>? arguments,
    required T Function(Object? value) decode,
    bool logFailure = false,
    bool throwOnFailure = false,
    bool requireAndroid = false,
    String unsupportedMessage = 'SAF requires Android',
  }) async {
    if (!_isAndroid()) {
      if (requireAndroid) throw UnsupportedError(unsupportedMessage);
      return null;
    }
    final result = await _client.invoke<T>(
      method,
      arguments: arguments,
      decode: decode,
    );
    if (result case NativeFailure<T>()) {
      if (logFailure) _logOptionalFailure(method, result);
      if (throwOnFailure) {
        throw PlatformException(
          code: result.code,
          message: result.message,
          details: result.details,
        );
      }
      return null;
    }
    return result.valueOrNull;
  }

  static Map<String, Object?>? _decodeOptionalMap(Object? value) =>
      value == null ? null : Map<String, Object?>.from(value as Map);

  static List<Object?> _decodeObjectList(Object? value) =>
      (value as List).cast<Object?>();

  static String? _decodeOptionalString(Object? value) => value as String?;

  static bool _decodeBool(Object? value) => value == true;

  bool get _isWindowsOnly => _isWindows() && !_isAndroid();

  Future<List<String>?> listChildFolders(String folderPath) async {
    final value = await _invokeAndroid<List<Object?>>(
      FileCacheMethod.listChildFolders,
      arguments: <String, Object?>{'folder': folderPath},
      decode: _decodeObjectList,
      logFailure: true,
    );
    return value
        ?.map((item) => item?.toString().trim() ?? '')
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  Future<String?> pickAudioFolder() async {
    final raw = await _invokeAndroid<Map<String, Object?>?>(
      FileCacheMethod.pickAudioFolder,
      decode: _decodeOptionalMap,
    );
    final pathValue = raw?['path']?.toString().trim();
    return pathValue == null || pathValue.isEmpty ? null : pathValue;
  }

  Future<List<PickedAudioFile>?> pickAudioFiles() async {
    final raw = await _invokeAndroid<Map<String, Object?>?>(
      FileCacheMethod.pickAudioFiles,
      decode: _decodeOptionalMap,
    );
    final items = raw?['files'];
    if (items is! List) return null;
    final files = <PickedAudioFile>[];
    for (final item in items) {
      if (item is! Map) continue;
      final map = item.cast<Object?, Object?>();
      final uri = map['uri']?.toString().trim();
      final name = map['name']?.toString().trim();
      final audioTypeHint = name == null || name.isEmpty
          ? (uri ?? '')
          : path.normalize(name);
      if (uri == null || uri.isEmpty || !isSupportedMediaFile(audioTypeHint)) {
        continue;
      }
      files.add(
        PickedAudioFile(
          uri: uri,
          name: name == null || name.isEmpty
              ? PathDisplay.fileName(uri, withoutExtension: true)
              : name,
        ),
      );
    }
    return files;
  }

  Future<String?> cacheFromUri({
    required String uri,
    required String name,
    required int index,
  }) => _invokeAndroid<String?>(
    FileCacheMethod.cacheFromUri,
    arguments: <String, Object?>{'uri': uri, 'name': name, 'index': index},
    decode: _decodeOptionalString,
  );

  Future<Map<String, Object?>?> renameDocument({
    required String path,
    required String name,
    bool preserveExtension = false,
  }) => _invokeAndroid<Map<String, Object?>?>(
    FileCacheMethod.renameDocument,
    arguments: <String, Object?>{
      'path': path,
      'name': name,
      'preserveExtension': preserveExtension,
    },
    decode: _decodeOptionalMap,
  );

  Future<PersistedUriPermissionReconcileResult?>
  reconcilePersistedUriPermissions(Iterable<String> retainedUris) async {
    if (!_isAndroid()) return null;
    final value = await _invokeAndroid<Map<String, Object?>>(
      FileCacheMethod.reconcilePersistedUriPermissions,
      arguments: <String, Object?>{
        'retainedUris': retainedUris.toSet().toList(growable: false),
      },
      decode: (value) => Map<String, Object?>.from(value as Map),
      logFailure: true,
    );
    if (value == null) return null;
    return PersistedUriPermissionReconcileResult(
      retainedCount: (value['retainedCount'] as num?)?.toInt() ?? 0,
      releasedCount: (value['releasedCount'] as num?)?.toInt() ?? 0,
      failedUris:
          (value['failedUris'] as List?)
              ?.map((item) => item?.toString().trim() ?? '')
              .where((item) => item.isNotEmpty)
              .toList(growable: false) ??
          const <String>[],
    );
  }

  Future<List<CoverImageReference>> discoverRootImages({
    required String path,
    String? groupKey,
    required String rootFolder,
    bool recursive = true,
    bool preferredOnly = false,
  }) async {
    if (_isWindowsOnly) {
      // File-system overrides are scoped to the calling isolate.
      return (await _runWindowsDiscovery(
        () => _discoverWindowsFilesSync(
          rootFolder,
          wantImages: true,
          wantTexts: false,
          recursive: recursive,
          preferredOnly: preferredOnly,
          missingMessage: 'Image directory is unavailable.',
        ),
        debugName: 'windows_image_discovery',
      )).images;
    }
    final raw = await _invokeAndroid<List<Object?>>(
      FileCacheMethod.discoverRootImages,
      arguments: <String, Object?>{
        'path': path,
        'groupKey': groupKey,
        'rootFolder': rootFolder,
        'recursive': recursive,
        'preferredOnly': preferredOnly,
      },
      decode: _decodeObjectList,
      logFailure: true,
      throwOnFailure: true,
    );
    return raw
            ?.map(CoverImageReference.fromPlatformValue)
            .whereType<CoverImageReference>()
            .toList(growable: false) ??
        const <CoverImageReference>[];
  }

  Future<List<Map<String, String>>> discoverWorkTexts(String folderPath) async {
    if (_isWindowsOnly) {
      try {
        return (await _runWindowsDiscovery(
          () => _discoverWindowsFilesSync(
            folderPath,
            wantImages: false,
            wantTexts: true,
            recursive: true,
            preferredOnly: false,
            missingMessage: 'Document directory is unavailable.',
          ),
          debugName: 'windows_work_text_discovery',
        )).texts;
      } catch (error, stackTrace) {
        AppLogService.warning(
          'windows_discover_work_texts_failed',
          error: error,
          stackTrace: stackTrace,
        );
        rethrow;
      }
    }
    final raw = await _invokeAndroid<List<Object?>>(
      FileCacheMethod.discoverWorkTexts,
      arguments: <String, Object?>{'folder': folderPath},
      decode: _decodeObjectList,
      logFailure: true,
      throwOnFailure: true,
    );
    return raw
            ?.map((item) {
              if (item is! Map) return null;
              return item.map(
                (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
              );
            })
            .whereType<Map<String, String>>()
            .toList(growable: false) ??
        const <Map<String, String>>[];
  }

  Future<({List<Map<String, String>> texts, List<CoverImageReference> images})>
  discoverWindowsWorkFiles(String folderPath, {bool strict = false}) async {
    if (!_isWindowsOnly) {
      throw UnsupportedError(
        'Combined local work file discovery is only supported on Windows.',
      );
    }
    return _runWindowsDiscovery(
      () => _discoverWindowsFilesSync(
        folderPath,
        wantImages: true,
        wantTexts: true,
        recursive: true,
        preferredOnly: false,
        missingMessage: 'Document directory is unavailable.',
        strict: strict,
      ),
      debugName: 'windows_work_files_discovery',
    );
  }

  static Future<T> _runWindowsDiscovery<T>(
    T Function() action, {
    required String debugName,
  }) => IOOverrides.current == null
      ? Isolate.run(action, debugName: debugName)
      : Future<T>.sync(action);

  static ({List<Map<String, String>> texts, List<CoverImageReference> images})
  _discoverWindowsFilesSync(
    String folderPath, {
    required bool wantImages,
    required bool wantTexts,
    required bool recursive,
    required bool preferredOnly,
    required String missingMessage,
    bool strict = false,
  }) {
    final directory = Directory(folderPath);
    if (!directory.existsSync()) {
      throw FileSystemException(missingMessage, folderPath);
    }
    final texts = <Map<String, String>>[];
    final imageFiles = <File>[];
    final pendingDirs = <Directory>[directory];
    var isRoot = true;
    while (pendingDirs.isNotEmpty) {
      final current = pendingDirs.removeLast();
      final List<FileSystemEntity> entries;
      try {
        entries = current.listSync(followLinks: false);
      } on FileSystemException {
        if (isRoot || strict) rethrow;
        continue;
      }
      final scanningRoot = isRoot;
      isRoot = false;
      final rootTopPriority = <File>[];
      for (final entity in entries) {
        if (entity is File) {
          final filePath = entity.path;
          if (wantImages && _windowsImageExtension.hasMatch(filePath)) {
            imageFiles.add(entity);
            if (scanningRoot &&
                preferredOnly &&
                _windowsImagePriority(filePath) <
                    _windowsPreferredCoverNames.length) {
              rootTopPriority.add(entity);
            }
          } else if (wantTexts &&
              _windowsWorkTextExtensions.contains(
                path.extension(filePath).toLowerCase(),
              )) {
            try {
              final relativePath = path
                  .relative(filePath, from: folderPath)
                  .replaceAll(r'\', '/');
              texts.add({
                'name': path.basename(filePath),
                'relativePath': relativePath,
                'path': filePath,
                'fileSizeBytes': entity.lengthSync().toString(),
              });
            } on FileSystemException {
              if (strict) rethrow;
              // Skip unreadable or vanished text files.
            }
          }
        } else if (recursive && entity is Directory) {
          pendingDirs.add(entity);
        }
      }
      if (rootTopPriority.isNotEmpty) {
        rootTopPriority.sort(_compareWindowsImages);
        for (final file in rootTopPriority) {
          try {
            return (
              texts: texts,
              images: <CoverImageReference>[
                CoverImageReference(
                  displayPath: file.path,
                  sourcePath: file.path,
                  fileSizeBytes: file.lengthSync(),
                ),
              ],
            );
          } on FileSystemException {
            if (strict) rethrow;
            // Skip unreadable or vanished image files.
          }
        }
      }
    }
    if (wantTexts) {
      texts.sort(
        (a, b) => a['relativePath']!.toLowerCase().compareTo(
          b['relativePath']!.toLowerCase(),
        ),
      );
    }
    final images = <CoverImageReference>[];
    if (wantImages) {
      imageFiles.sort(_compareWindowsImages);
      for (final file in imageFiles) {
        try {
          images.add(
            CoverImageReference(
              displayPath: file.path,
              sourcePath: file.path,
              fileSizeBytes: file.lengthSync(),
            ),
          );
          if (preferredOnly) break;
        } on FileSystemException {
          if (strict) rethrow;
          // Skip unreadable or vanished image files.
        }
      }
    }
    return (texts: texts, images: images);
  }

  static final RegExp _windowsImageExtension = RegExp(
    r'\.(png|jpe?g|webp|bmp|gif)$',
    caseSensitive: false,
  );

  static const List<String> _windowsPreferredCoverNames = <String>[
    'cover',
    'folder',
    'front',
    'album',
    'artwork',
    'poster',
  ];

  static int _windowsImagePriority(String filePath) {
    final stem = path.basenameWithoutExtension(filePath).trim().toLowerCase();
    final exact = _windowsPreferredCoverNames.indexOf(stem);
    if (exact >= 0) return exact;
    for (var i = 0; i < _windowsPreferredCoverNames.length; i++) {
      if (stem.contains(_windowsPreferredCoverNames[i])) {
        return 100 + i;
      }
    }
    return 200;
  }

  static int _compareWindowsImages(File a, File b) {
    final priority = _windowsImagePriority(
      a.path,
    ).compareTo(_windowsImagePriority(b.path));
    if (priority != 0) return priority;
    final lower = a.path.toLowerCase().compareTo(b.path.toLowerCase());
    if (lower != 0) return lower;
    return a.path.compareTo(b.path);
  }

  static const Set<String> _windowsWorkTextExtensions = {
    ...supportedSubtitleExtensions,
    '.md',
    '.pdf',
  };

  Future<void> withLanDocument(
    String uri,
    Future<void> Function(int length, Stream<Uint8List> Function(int, int) read)
        serve,
  ) async {
    if (!_isAndroid()) throw UnsupportedError('Android document required');
    final opened = await _client.invoke<(int, int)>(
      FileCacheMethod.openLanDocument,
      arguments: {'path': uri},
      decode: (raw) {
        final map = raw as Map;
        return (map['id'] as int, map['length'] as int);
      },
    );
    final document = opened.valueOrNull;
    if (document == null) throw const FileSystemException('Cannot open document');
    final (id, length) = document;
    Stream<Uint8List> read(int start, int end) async* {
      var skip = start;
      while (start < end) {
        final result = await _client.invoke<Uint8List>(
          FileCacheMethod.readLanDocument,
          arguments: {
            'id': id,
            'skip': skip,
            'count': (end - start).clamp(1, 256 * 1024),
          },
          decode: (raw) => raw as Uint8List,
        );
        final bytes = result.valueOrNull;
        if (bytes == null || bytes.isEmpty || bytes.length > end - start) {
          throw const FileSystemException('Incomplete document stream');
        }
        yield bytes;
        start += bytes.length;
        skip = 0;
      }
    }

    try {
      await serve(length, read);
    } finally {
      final result = await _client.invoke<bool>(
        FileCacheMethod.closeLanDocument,
        arguments: {'id': id},
        decode: (raw) => raw as bool,
      );
      _logOptionalFailure(FileCacheMethod.closeLanDocument, result);
    }
  }

  Future<Uint8List?> readDocumentBytes(String filePath) async {
    if (!filePath.startsWith('content://')) {
      try {
        return await _runWindowsDiscovery<Uint8List?>(
          () => _readLocalFileBytesSync(filePath),
          debugName: 'read_document_bytes',
        );
      } catch (error, stackTrace) {
        AppLogService.warning(
          'read_document_bytes_failed',
          error: error,
          stackTrace: stackTrace,
        );
        return null;
      }
    }
    return _invokeAndroid<Uint8List?>(
      FileCacheMethod.readDocumentBytes,
      arguments: <String, Object?>{'path': filePath},
      decode: (value) => value is Uint8List
          ? value
          : (value is List ? Uint8List.fromList(value.cast<int>()) : null),
    );
  }

  static Uint8List? _readLocalFileBytesSync(String filePath) {
    final file = File(filePath);
    if (!file.existsSync()) return null;
    return file.readAsBytesSync();
  }

  static String _sha256HexSync(Uint8List bytes) =>
      sha256.convert(bytes).toString();

  Future<bool> stageWorkPdf(String source, String destination) async =>
      await _invokeAndroid<bool>(
        FileCacheMethod.stageWorkPdf,
        arguments: <String, Object?>{'path': source, 'destination': destination},
        decode: _decodeBool,
      ) ??
      false;

  Future<void> cancelWorkPdf(String destination) => _invokeAndroid<void>(
    FileCacheMethod.cancelWorkPdf,
    arguments: {'destination': destination},
    decode: (_) {},
    logFailure: true,
  );

  Future<String?> resolveTrackCover({
    required String path,
    String? groupKey,
    String? rootFolder,
    bool propagateFailure = false,
  }) async {
    if (_isWindowsOnly) {
      return WindowsMediaTools.instance.extractImage(
        path,
        videoFrame: false,
        propagateFailure: propagateFailure,
      );
    }
    return _invokeAndroid<String?>(
      FileCacheMethod.resolveTrackCover,
      arguments: <String, Object?>{
        'path': path,
        'groupKey': groupKey,
        'rootFolder': rootFolder,
      },
      decode: _decodeOptionalString,
      logFailure: !propagateFailure,
      throwOnFailure: propagateFailure,
    );
  }

  Future<String?> cacheWorkImage(String folder, String source) =>
      _invokeAndroid<String?>(
        FileCacheMethod.cacheWorkImage,
        arguments: {'folder': folder, 'path': source},
        decode: _decodeOptionalString,
        logFailure: true,
      );

  /// Writes one bounded, aspect-preserving thumbnail outside the UI isolate.
  Future<bool> createImageThumbnail({
    required String source,
    required String destination,
    required int maxEdge,
    int quality = 88,
  }) async {
    if (source.isEmpty ||
        destination.isEmpty ||
        maxEdge < 1 ||
        maxEdge > 4096 ||
        quality < 1 ||
        quality > 100) {
      throw ArgumentError('Invalid thumbnail arguments.');
    }
    if (_isWindowsOnly) {
      final createdByWic = await WindowsDesktopService.instance
          .createImageThumbnail(
            source: source,
            destination: destination,
            maxEdge: maxEdge,
            quality: quality,
          );
      if (createdByWic) return true;
      return WindowsMediaTools.instance.createImageThumbnail(
        source,
        destination: destination,
        maxEdge: maxEdge,
        quality: quality,
      );
    }
    return await _invokeAndroid<bool>(
          FileCacheMethod.createImageThumbnail,
          arguments: {
            'path': source,
            'destination': destination,
            'maxEdge': maxEdge,
            'quality': quality,
          },
          decode: _decodeBool,
          throwOnFailure: true,
        ) ??
        false;
  }

  /// Display paths cannot establish parenthood for opaque SAF document IDs.
  Future<List<Map<String, Object?>>> discoverWorkSourcePaths(
    String folder,
  ) async =>
      await _invokeAndroid<List<Map<String, Object?>>>(
        FileCacheMethod.discoverWorkSourcePaths,
        arguments: {'folder': folder},
        decode: (value) => (value as List)
            .map((row) => Map<String, Object?>.from(row as Map))
            .toList(),
        requireAndroid: true,
        unsupportedMessage: 'SAF source mapping requires Android.',
        throwOnFailure: true,
      ) ??
      const [];

  Future<String?> resolveVideoFrame({
    required String path,
    int? modifiedAtMs,
  }) async {
    if (_isWindowsOnly) {
      return WindowsMediaTools.instance.extractImage(path, videoFrame: true);
    }
    return _invokeAndroid<String?>(
      FileCacheMethod.resolveVideoFrame,
      arguments: <String, Object?>{'path': path, 'modifiedAtMs': ?modifiedAtMs},
      decode: _decodeOptionalString,
      logFailure: true,
    );
  }

  Future<Duration?> resolveMediaDuration(
    String mediaPath, {
    bool background = false,
  }) async {
    if (_isWindowsOnly) {
      return WindowsMediaTools.instance.readDuration(mediaPath);
    }
    if (!_isAndroid()) return null;
    try {
      final pending = _client.invoke<num?>(
        FileCacheMethod.resolveMediaDuration,
        arguments: <String, Object?>{
          'path': mediaPath,
          if (background) 'background': true,
        },
        decode: (value) => value as num?,
      );
      // A Dart timeout cannot stop Android's underlying retriever. The serial
      // backfill waits for its result so it doesn't queue more abandoned reads.
      final result = await (background
          ? pending
          : pending.timeout(const Duration(seconds: 8)));
      if (result is NativeFailure<num?>) {
        _logOptionalFailure(FileCacheMethod.resolveMediaDuration, result);
      }
      final milliseconds = result.valueOrNull;
      if (milliseconds == null || milliseconds <= 0) return null;
      return Duration(milliseconds: milliseconds.toInt());
    } catch (_) {
      return null;
    }
  }

  /// Resolves durations for multiple media paths in a single platform call on
  /// Android, returning only paths whose duration could be determined (> 0ms).
  Future<Map<String, Duration>> resolveMediaDurations(
    List<String> mediaPaths, {
    bool background = false,
  }) async {
    if (mediaPaths.isEmpty) return const <String, Duration>{};
    if (_isWindowsOnly) {
      return WindowsMediaTools.instance.readHeaderDurationsBatch(mediaPaths);
    }
    if (!_isAndroid()) return const <String, Duration>{};
    try {
      final pending = _client.invoke<Map<Object?, Object?>>(
        FileCacheMethod.resolveMediaDurations,
        arguments: <String, Object?>{
          'paths': mediaPaths,
          if (background) 'background': true,
        },
        decode: (value) => value is Map
            ? Map<Object?, Object?>.from(value)
            : const <Object?, Object?>{},
      );
      final result = await (background
          ? pending
          : pending.timeout(const Duration(seconds: 30)));
      if (result is NativeFailure<Map<Object?, Object?>>) {
        _logOptionalFailure(FileCacheMethod.resolveMediaDurations, result);
        return const <String, Duration>{};
      }
      final raw = result.valueOrNull;
      if (raw == null || raw.isEmpty) return const <String, Duration>{};
      final durations = <String, Duration>{};
      for (final entry in raw.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is num && value > 0) {
          durations[key] = Duration(milliseconds: value.toInt());
        }
      }
      return durations;
    } catch (_) {
      return const <String, Duration>{};
    }
  }

  Future<Map<String, Object?>?> resolveTrackSubtitle({
    required String path,
    String? groupKey,
  }) => _invokeAndroid<Map<String, Object?>?>(
    FileCacheMethod.resolveTrackSubtitle,
    arguments: <String, Object?>{'path': path, 'groupKey': groupKey},
    decode: _decodeOptionalMap,
    logFailure: true,
  );

  Future<String> writeTrackSubtitle({
    required String trackPath,
    String? groupKey,
    required String path,
    required Uint8List bytes,
    required String expectedRevision,
  }) async =>
      (await _invokeAndroid<String>(
        FileCacheMethod.writeTrackSubtitle,
        arguments: <String, Object?>{
          'trackPath': trackPath,
          'groupKey': ?groupKey,
          'path': path,
          'bytes': bytes,
          'expectedRevision': expectedRevision,
        },
        decode: (value) => value as String,
        requireAndroid: true,
        throwOnFailure: true,
      ))!;

  Future<Set<String>> checkTrackSubtitles(
    Map<String, String?> groupKeys,
  ) async {
    if (!_isAndroid() || groupKeys.isEmpty) return const {};
    final value = await _invokeAndroid<List<String>>(
      FileCacheMethod.checkTrackSubtitles,
      arguments: <String, Object?>{
        'paths': groupKeys.keys.toList(growable: false),
        'groupKeys': groupKeys.values.map((key) => key ?? '').toList(),
      },
      decode: (value) => List<String>.from(value as List),
      logFailure: true,
    );
    return value?.toSet() ?? const {};
  }

  Future<List<({String sourcePath, String name})>> listTrackSubtitles({
    required String trackPath,
    String? groupKey,
  }) async {
    if (!trackPath.startsWith('content://')) {
      final files = await findSubtitleFilesForAudio(
        trackPath,
        includeTranslations: true,
      );
      return files
          .map(
            (file) => (sourcePath: file.path, name: path.basename(file.path)),
          )
          .toList(growable: false);
    }
    return await _invokeAndroid<List<({String sourcePath, String name})>>(
          FileCacheMethod.listTrackSubtitles,
          arguments: {'trackPath': trackPath, 'groupKey': ?groupKey},
          decode: (value) => (value as List)
              .map((item) {
                final entry = item as Map;
                return (
                  sourcePath: entry['sourcePath'] as String,
                  name: entry['name'] as String,
                );
              })
              .toList(growable: false),
          requireAndroid: true,
          throwOnFailure: true,
        ) ??
        const [];
  }

  static Future<String> saveNewSubtitleFile({
    required Directory directory,
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (fileName.isEmpty ||
        fileName.contains(RegExp(r'[/\\]')) ||
        !supportedSubtitleExtensions.contains(
          path.extension(fileName).toLowerCase(),
        )) {
      throw ArgumentError.value(fileName, 'fileName');
    }
    final names = await directory
        .list(followLinks: false)
        .map((entry) => path.basename(entry.path).toLowerCase())
        .toSet();
    final extension = path.extension(fileName);
    final stem = path.withoutExtension(fileName);
    for (var version = 1; ; version++) {
      final name = version == 1 ? fileName : '$stem.$version$extension';
      if (names.contains(name.toLowerCase())) continue;
      final destination = File(path.join(directory.path, name));
      try {
        // Exclusive creation also protects against a concurrent save after listing.
        await destination.create(exclusive: true);
      } on FileSystemException {
        if (await FileSystemEntity.type(destination.path) !=
            FileSystemEntityType.notFound) {
          continue;
        }
        rethrow;
      }
      try {
        await destination.writeAsBytes(bytes, flush: true);
        return destination.path;
      } catch (_) {
        await destination.delete();
        rethrow;
      }
    }
  }

  Future<PrimarySubtitleRevision> primarySubtitleRevision({
    required String trackPath,
    String? groupKey,
  }) async {
    final options = await listTrackSubtitles(
      trackPath: trackPath,
      groupKey: groupKey,
    );
    final primary = options
        .where((entry) => !isTranslatedSubtitleFile(entry.name))
        .firstOrNull;
    if (primary == null) return (sourcePath: null, revision: null);
    final bytes = await readDocumentBytes(primary.sourcePath);
    if (bytes == null) {
      throw FileSystemException(
        'Cannot read primary subtitle',
        primary.sourcePath,
      );
    }
    final revision = await _runWindowsDiscovery<String>(
      () => _sha256HexSync(bytes),
      debugName: 'primary_subtitle_sha256',
    );
    return (sourcePath: primary.sourcePath, revision: revision);
  }

  Future<String> saveTranscribedSubtitle({
    required String trackPath,
    String? groupKey,
    required Uint8List bytes,
    required PrimarySubtitleRevision expected,
  }) async {
    if (trackPath.startsWith('content://')) {
      return (await _invokeAndroid<String>(
        FileCacheMethod.writeTrackSubtitle,
        arguments: {
          'trackPath': trackPath,
          'groupKey': ?groupKey,
          'extension': '.srt',
          'bytes': bytes,
          'replacePrimary': true,
          'primaryPath': ?expected.sourcePath,
          'primaryRevision': ?expected.revision,
        },
        decode: (value) => value as String,
        requireAndroid: true,
        throwOnFailure: true,
      ))!;
    }
    if (!await File(trackPath).exists()) {
      throw FileSystemException('Audio file is unavailable', trackPath);
    }
    final directory = File(trackPath).parent;
    final staging = await directory.createTemp('.doujin-subtitle-');
    final temporary = File(path.join(staging.path, 'subtitle.srt'));
    final backup = File(path.join(staging.path, 'original'));
    File? primary;
    File? reserved;
    var committed = false;
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      final current = await primarySubtitleRevision(
        trackPath: trackPath,
        groupKey: groupKey,
      );
      if (current != expected) throw PlatformException(code: 'subtitle_exists');
      final stem = path.basenameWithoutExtension(trackPath);
      final siblingNames = await directory
          .list(followLinks: false)
          .map((entry) => path.basename(entry.path).toLowerCase())
          .toSet();
      if (current.sourcePath case final primaryPath?) {
        primary = File(primaryPath);
        await primary.rename(backup.path);
        final stagedRevision = await sha256.bind(backup.openRead()).first;
        if (stagedRevision.toString() != expected.revision) {
          throw PlatformException(code: 'subtitle_exists');
        }
        siblingNames.remove(path.basename(primaryPath).toLowerCase());
      }
      var version = 0;
      while (true) {
        final name = switch (version++) {
          0 => '$stem.srt',
          1 => '$stem.asr.srt',
          final index => '$stem.asr.$index.srt',
        };
        if (siblingNames.contains(name.toLowerCase())) continue;
        final target = File(path.join(directory.path, name));
        try {
          await target.create(exclusive: true);
        } on FileSystemException {
          if (!await target.exists()) rethrow;
          if (version == 1) {
            throw PlatformException(code: 'subtitle_exists');
          }
          continue;
        }
        reserved = target;
        await temporary.rename(target.path);
        committed = true;
        return target.path;
      }
    } finally {
      if (!committed && reserved != null) {
        try {
          if (await reserved.exists()) await reserved.delete();
        } on Object catch (error, stackTrace) {
          AppLogService.warning(
            'transcribed_subtitle_reserved_cleanup_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      if (await backup.exists()) {
        if (committed) {
          try {
            await backup.delete();
          } on Object catch (error, stackTrace) {
            AppLogService.warning(
              'transcribed_subtitle_backup_cleanup_failed',
              error: error,
              stackTrace: stackTrace,
            );
          }
        } else if (primary != null) {
          // Reserve primary.path exclusively before restoring so we never
          // overwrite a file created concurrently by another writer.
          var reservedRestore = false;
          try {
            await primary.create(exclusive: true);
            reservedRestore = true;
            await backup.rename(primary.path);
          } on Object catch (error, stackTrace) {
            if (reservedRestore) {
              try {
                if (await primary.exists()) await primary.delete();
              } on Object catch (cleanupError, cleanupStack) {
                AppLogService.warning(
                  'transcribed_subtitle_restore_cleanup_failed',
                  error: cleanupError,
                  stackTrace: cleanupStack,
                );
              }
            }
            AppLogService.warning(
              'transcribed_subtitle_backup_restore_failed',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
      }
      try {
        if (await temporary.exists()) await temporary.delete();
      } on Object catch (error, stackTrace) {
        AppLogService.warning(
          'transcribed_subtitle_temp_cleanup_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
      try {
        if (await staging.exists()) await staging.delete();
      } on Object catch (error, stackTrace) {
        AppLogService.warning(
          'transcribed_subtitle_staging_cleanup_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<String?> saveTrackSubtitle({
    required String trackPath,
    String? groupKey,
    required String extension,
    required Uint8List bytes,
    String? sourcePath,
    bool overwrite = false,
    bool createNew = false,
    String? fileNameSuffix,
  }) async {
    if (!supportedSubtitleExtensions.contains(extension.toLowerCase())) {
      throw ArgumentError.value(extension, 'extension');
    }
    if (createNew &&
        (sourcePath != null ||
            overwrite ||
            fileNameSuffix == null ||
            !RegExp(r'^\.translated\.[a-zA-Z-]+$').hasMatch(fileNameSuffix))) {
      throw ArgumentError(
        'New subtitles require a translation suffix without replacement.',
      );
    }
    if (trackPath.startsWith('content://') ||
        sourcePath?.startsWith('content://') == true) {
      return _invokeAndroid<String>(
        FileCacheMethod.writeTrackSubtitle,
        arguments: {
          'trackPath': trackPath,
          'groupKey': ?groupKey,
          'extension': extension,
          'bytes': bytes,
          'sourcePath': ?sourcePath,
          'overwrite': overwrite,
          if (createNew) 'createNew': true,
          'fileNameSuffix': ?fileNameSuffix,
        },
        decode: (value) => value as String,
        requireAndroid: true,
        throwOnFailure: true,
      );
    }
    if (!await File(trackPath).exists()) {
      throw FileSystemException('Audio file is unavailable', trackPath);
    }
    if (createNew) {
      return saveNewSubtitleFile(
        directory: Directory(path.dirname(trackPath)),
        fileName: '${path.basename(trackPath)}$fileNameSuffix$extension',
        bytes: bytes,
      );
    }
    final destination = path.join(
      path.dirname(trackPath),
      '${path.basenameWithoutExtension(trackPath)}$extension',
    );
    final source = sourcePath == null ? null : File(sourcePath);
    if (source != null && !await source.exists()) {
      throw FileSystemException('Subtitle file is unavailable', sourcePath);
    }
    final stem = subtitleMatchStem(trackPath);
    final current = await findSubtitleFileForAudio(trackPath);
    if (sourcePath != null && current != null && !overwrite) {
      throw PlatformException(code: 'subtitle_exists');
    }
    final oldFiles = <File>[];
    await for (final entity in Directory(path.dirname(trackPath)).list()) {
      if (entity is File &&
          subtitleMatchStem(entity.path) == stem &&
          supportedSubtitleExtensions.contains(
            path.extension(entity.path).toLowerCase(),
          ) &&
          !path.equals(
            path.absolute(entity.path),
            path.absolute(destination),
          ) &&
          (source == null ||
              !path.equals(
                path.absolute(entity.path),
                path.absolute(source.path),
              ))) {
        oldFiles.add(entity);
      }
    }
    final target = File(destination);
    final sameSource =
        source != null &&
        path.equals(path.absolute(source.path), path.absolute(destination));
    final staged = <File, String>{};
    final transaction = DateTime.now().microsecondsSinceEpoch;
    final temporary = File('$destination.$transaction.tmp');
    var committed = false;
    try {
      if (!sameSource) {
        await temporary.writeAsBytes(bytes, flush: true);
        if (await target.exists()) oldFiles.add(target);
      }
      for (final old in oldFiles) {
        final backup = '$destination.$transaction.${staged.length}.bak';
        await old.rename(backup);
        staged[File(backup)] = old.path;
      }
      if (!sameSource) {
        await temporary.rename(destination);
        committed = true;
      }
      if (source != null && !sameSource) await source.delete();
    } catch (_) {
      if (committed) {
        try {
          if (await target.exists()) await target.delete();
        } on Object catch (rollbackError, rollbackStack) {
          AppLogService.warning(
            'subtitle_target_rollback_failed',
            error: rollbackError,
            stackTrace: rollbackStack,
          );
        }
      }
      for (final entry in staged.entries) {
        final destinationFile = File(entry.value);
        var reservedRestore = false;
        try {
          if (await entry.key.exists()) {
            await destinationFile.create(exclusive: true);
            reservedRestore = true;
            await entry.key.rename(entry.value);
          }
        } on Object catch (rollbackError, rollbackStack) {
          if (reservedRestore) {
            try {
              if (await destinationFile.exists()) {
                await destinationFile.delete();
              }
            } on Object catch (cleanupError, cleanupStack) {
              AppLogService.warning(
                'subtitle_restore_cleanup_failed',
                error: cleanupError,
                stackTrace: cleanupStack,
              );
            }
          }
          AppLogService.warning(
            'subtitle_backup_restore_failed',
            error: rollbackError,
            stackTrace: rollbackStack,
          );
        }
      }
      try {
        if (await temporary.exists()) await temporary.delete();
      } on Object catch (cleanupError, cleanupStack) {
        AppLogService.warning(
          'subtitle_temp_cleanup_failed',
          error: cleanupError,
          stackTrace: cleanupStack,
        );
      }
      rethrow;
    }
    for (final backup in staged.keys) {
      try {
        await backup.delete();
      } on Object catch (error, stackTrace) {
        AppLogService.warning(
          'subtitle_backup_cleanup_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    return destination;
  }

  Future<CoverImageReference?> writeFileBytesToFolder({
    required String folder,
    required String name,
    required Uint8List bytes,
    String? mimeType,
  }) => _invokeAndroid<CoverImageReference?>(
    FileCacheMethod.writeFileBytesToFolder,
    arguments: <String, Object?>{
      'folder': folder,
      'name': name,
      'bytes': bytes,
      'mimeType': mimeType,
    },
    decode: CoverImageReference.fromPlatformValue,
  );

  Future<bool?> documentPathExistence(String path) => _invokeAndroid<bool?>(
    FileCacheMethod.documentPathExists,
    arguments: <String, Object?>{'path': path},
    decode: (value) => value as bool?,
  );

  Future<bool> documentPathExists(String path) async =>
      (await documentPathExistence(path)) ?? false;

  Future<bool> openContainingFolder(String targetPath) async {
    if (!_isWindowsOnly) return false;
    final result = await _client.invoke<bool>(
      FileCacheMethod.openContainingFolder,
      arguments: <String, Object?>{'path': targetPath},
      decode: (value) => value as bool,
    );
    _logOptionalFailure(FileCacheMethod.openContainingFolder, result);
    return result.valueOrNull ?? false;
  }

  Future<String?> resolveDocumentFileSystemPath(String path) async {
    final resolved = (await _invokeAndroid<String?>(
      FileCacheMethod.resolveDocumentFileSystemPath,
      arguments: <String, Object?>{'path': path},
      decode: (value) => value?.toString(),
    ))?.trim();
    return resolved == null || resolved.isEmpty ? null : resolved;
  }

  /// Returns the provider's actual relative path, which may differ from the request.
  Future<({String name, String uri})?> createArchiveEntry({
    required String parent,
    required bool root,
    required String name,
    String? source,
  }) => _invokeAndroid(
    FileCacheMethod.createArchiveEntry,
    arguments: {
      'parent': parent,
      'root': root,
      'name': name,
      'directory': source == null,
      'source': source,
    },
    decode: (value) {
      final entry = value as Map;
      return (name: entry['name'] as String, uri: entry['uri'] as String);
    },
    logFailure: true,
  );

  Future<bool> rollbackArchiveEntry(String uri, int? crc) async =>
      await _invokeAndroid<bool>(
        FileCacheMethod.rollbackArchiveEntry,
        arguments: {'uri': uri, 'directory': crc == null, 'crc': crc},
        decode: (value) => value as bool,
        logFailure: true,
      ) ??
      false;

  Future<String?> ensureFolderPath({
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) => _invokeAndroid<String?>(
    FileCacheMethod.ensureFolderPath,
    arguments: <String, Object?>{
      'folder': folder,
      'relativePath': relativePath,
      'overwrite': overwrite,
    },
    decode: (value) => value as String?,
  );

  Future<bool> copyFileToFolder({
    required String sourcePath,
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async =>
      await _invokeAndroid<bool>(
        FileCacheMethod.copyFileToFolder,
        arguments: <String, Object?>{
          'sourcePath': sourcePath,
          'folder': folder,
          'relativePath': relativePath,
          'overwrite': overwrite,
        },
        decode: (value) => value as bool,
      ) ??
      false;

  Future<String?> exportFile({
    required String sourcePath,
    required String fileName,
    required String mimeType,
  }) => _invokeAndroid<String?>(
    FileCacheMethod.exportFile,
    arguments: <String, Object?>{
      'sourcePath': sourcePath,
      'fileName': fileName,
      'mimeType': mimeType,
    },
    decode: (value) => value as String?,
  );

  Future<bool> deleteDocumentPath(String path) async =>
      await _invokeAndroid<bool>(
        FileCacheMethod.deleteDocumentPath,
        arguments: <String, Object?>{'path': path},
        decode: (value) => value as bool,
      ) ??
      false;

  Future<StorageUsagePlatformSnapshot?> readLibraryStorageUsage(
    Iterable<String> paths,
  ) async {
    if (!_isWindowsOnly) return readStorageUsage();
    final drives = <String>{};
    for (final file in paths) {
      if (_drivePath.hasMatch(file)) {
        drives.add(file[0].toUpperCase() + r':\');
      }
    }
    final roots = drives.toList()..sort();
    final volumes = await Future.wait(roots.map(_readStorageUsage));
    var total = 0;
    var available = 0;
    for (final volume in volumes) {
      if (volume == null || volume.totalBytes <= 0 || volume.availableBytes < 0) {
        return null;
      }
      total += volume.totalBytes;
      available += volume.availableBytes.clamp(0, volume.totalBytes);
    }
    return StorageUsagePlatformSnapshot(
      totalBytes: total,
      availableBytes: available,
      storageRoots: roots,
      noLocalDrives: roots.isEmpty,
    );
  }

  static final _drivePath = RegExp(r'^[a-zA-Z]:[\\/]');

  Future<StorageUsagePlatformSnapshot?> readStorageUsage() =>
      _readStorageUsage(null);

  Future<StorageUsagePlatformSnapshot?> _readStorageUsage(String? drive) async {
    if (!_isAndroid() && !_isWindows()) return null;
    final result = await _client.invoke<Map<String, Object?>>(
      FileCacheMethod.getStorageUsage,
      arguments: drive == null ? null : {'drive': drive},
      decode: (value) => Map<String, Object?>.from(value as Map),
    );
    final raw = result.valueOrNull;
    if (raw == null) return null;
    final totalBytes = (raw['totalBytes'] as num?)?.toInt();
    final availableBytes = (raw['availableBytes'] as num?)?.toInt();
    if (totalBytes == null || availableBytes == null) {
      return null;
    }
    return StorageUsagePlatformSnapshot(
      totalBytes: totalBytes,
      availableBytes: availableBytes,
      storageRoots: List<String>.unmodifiable(
        (raw['storageRoots'] as List? ?? const []).whereType<String>().where(
          (root) => root.isNotEmpty,
        ),
      ),
    );
  }

  Future<Map<String, Object?>?> readJsonDocument(
    Map<String, Object?> location,
  ) => _invokeAndroid<Map<String, Object?>?>(
    FileCacheMethod.readJsonDocument,
    arguments: location,
    decode: _decodeOptionalMap,
  );

  Future<Map<String, Object?>?> writeJsonDocument({
    required Map<String, Object?> location,
    required Uint8List bytes,
    required String mode,
    String? expectedRevision,
  }) => _invokeAndroid<Map<String, Object?>?>(
    FileCacheMethod.writeJsonDocument,
    arguments: <String, Object?>{
      ...location,
      'bytes': bytes,
      'mode': mode,
      'expectedRevision': expectedRevision,
    },
    decode: _decodeOptionalMap,
  );

  Future<Map<String, Object?>?> deleteJsonDocument({
    required Map<String, Object?> location,
    required String expectedRevision,
  }) => _invokeAndroid<Map<String, Object?>?>(
    FileCacheMethod.deleteJsonDocument,
    arguments: <String, Object?>{
      ...location,
      'expectedRevision': expectedRevision,
    },
    decode: _decodeOptionalMap,
  );

  Future<void> cancelActiveFolderScan() =>
      _folderScans.cancelActiveFolderScan();

  Future<NativeScanResult> _scanFolderLegacy(String folderPath) async {
    try {
      final result = await _client.invoke<List<dynamic>?>(
        FileCacheMethod.scanFolder,
        arguments: <String, Object?>{'folder': folderPath},
        decode: (value) => value as List<dynamic>?,
      );
      switch (result) {
        case NativeFailure<List<dynamic>?>(:final code, :final message):
          if (code == NativeErrorCode.serviceUnavailable ||
              code == 'notImplemented') {
            return NativeScanResult.notSupported();
          }
          return NativeScanResult.failed(code: code, message: message);
        case NativeSuccess<List<dynamic>?>(:final value):
          if (value == null) {
            return NativeScanResult.failed(
              code: 'scan_empty_response',
              message: 'Native scan returned null data.',
            );
          }
          final payload = await Isolate.run(
            () => parseNativeScanPayload(value),
          );
          return NativeScanResult.success(payload.tracks, payload.paths);
      }
    } catch (error, stackTrace) {
      AppLogService.error(
        'legacy_library_scan_failed',
        error: error,
        stackTrace: stackTrace,
      );
      return NativeScanResult.failed(
        code: 'scan_unknown_error',
        message: error.toString(),
      );
    }
  }
}

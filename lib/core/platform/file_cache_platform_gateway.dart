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
  });

  final int totalBytes;
  final int availableBytes;
  final List<String> storageRoots;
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

  Future<List<String>?> listChildFolders(String folderPath) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<List<Object?>>(
      FileCacheMethod.listChildFolders,
      arguments: <String, Object?>{'folder': folderPath},
      decode: (value) => (value as List).cast<Object?>(),
    );
    if (result case NativeSuccess<List<Object?>>(:final value)) {
      return value
          ?.map((item) => item?.toString().trim() ?? '')
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
    }
    _logOptionalFailure(FileCacheMethod.listChildFolders, result);
    return null;
  }

  Future<String?> pickAudioFolder() async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>?>(
      FileCacheMethod.pickAudioFolder,
      decode: (value) =>
          value == null ? null : Map<String, Object?>.from(value as Map),
    );
    final raw = result.valueOrNull;
    final pathValue = raw?['path']?.toString().trim();
    return pathValue == null || pathValue.isEmpty ? null : pathValue;
  }

  Future<List<PickedAudioFile>?> pickAudioFiles() async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>?>(
      FileCacheMethod.pickAudioFiles,
      decode: (value) =>
          value == null ? null : Map<String, Object?>.from(value as Map),
    );
    final raw = result.valueOrNull;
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
  }) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<String?>(
      FileCacheMethod.cacheFromUri,
      arguments: <String, Object?>{'uri': uri, 'name': name, 'index': index},
      decode: (value) => value as String?,
    );
    return result.valueOrNull;
  }

  Future<Map<String, Object?>?> renameDocument({
    required String path,
    required String name,
    bool preserveExtension = false,
  }) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>?>(
      FileCacheMethod.renameDocument,
      arguments: <String, Object?>{
        'path': path,
        'name': name,
        'preserveExtension': preserveExtension,
      },
      decode: (value) =>
          value == null ? null : Map<String, Object?>.from(value as Map),
    );
    return result.valueOrNull;
  }

  Future<PersistedUriPermissionReconcileResult?>
  reconcilePersistedUriPermissions(Iterable<String> retainedUris) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>>(
      FileCacheMethod.reconcilePersistedUriPermissions,
      arguments: <String, Object?>{
        'retainedUris': retainedUris.toSet().toList(growable: false),
      },
      decode: (value) => Map<String, Object?>.from(value as Map),
    );
    if (result case NativeFailure<Map<String, Object?>>()) {
      _logOptionalFailure(
        FileCacheMethod.reconcilePersistedUriPermissions,
        result,
      );
      return null;
    }
    final value = result.valueOrNull;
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
    if (_isWindows() && !_isAndroid()) {
      // File-system overrides are scoped to the calling isolate.
      return IOOverrides.current == null
          ? _discoverWindowsImagesInBackground(
              rootFolder,
              recursive,
              preferredOnly,
            )
          : _discoverWindowsImages(rootFolder, recursive, preferredOnly);
    }
    if (!_isAndroid()) return const <CoverImageReference>[];
    final result = await _client.invoke<List<Object?>>(
      FileCacheMethod.discoverRootImages,
      arguments: <String, Object?>{
        'path': path,
        'groupKey': groupKey,
        'rootFolder': rootFolder,
        'recursive': recursive,
        'preferredOnly': preferredOnly,
      },
      decode: (value) => (value as List).cast<Object?>(),
    );
    if (result is NativeFailure<List<Object?>>) {
      _logOptionalFailure(FileCacheMethod.discoverRootImages, result);
      throw PlatformException(
        code: result.code,
        message: result.message,
        details: result.details,
      );
    }
    final raw = result.valueOrNull;
    return raw
            ?.map(CoverImageReference.fromPlatformValue)
            .whereType<CoverImageReference>()
            .toList(growable: false) ??
        const <CoverImageReference>[];
  }

  Future<List<Map<String, String>>> discoverWorkTexts(String folderPath) async {
    if (_isWindows() && !_isAndroid()) {
      if (IOOverrides.current == null) {
        try {
          return await _discoverWindowsTextsInBackground(folderPath);
        } catch (error, stackTrace) {
          AppLogService.warning(
            'windows_discover_work_texts_failed',
            error: error,
            stackTrace: stackTrace,
          );
          rethrow;
        }
      }
      final directory = Directory(folderPath);
      if (!await directory.exists()) {
        throw FileSystemException(
          'Document directory is unavailable.',
          folderPath,
        );
      }
      try {
        return await _discoverWindowsTexts(directory, folderPath);
      } catch (error, stackTrace) {
        AppLogService.warning(
          'windows_discover_work_texts_failed',
          error: error,
          stackTrace: stackTrace,
        );
        rethrow;
      }
    }
    if (!_isAndroid()) return const <Map<String, String>>[];
    final result = await _client.invoke<List<Object?>>(
      FileCacheMethod.discoverWorkTexts,
      arguments: <String, Object?>{'folder': folderPath},
      decode: (value) => (value as List).cast<Object?>(),
    );
    if (result is NativeFailure<List<Object?>>) {
      _logOptionalFailure(FileCacheMethod.discoverWorkTexts, result);
      throw PlatformException(
        code: result.code,
        message: result.message,
        details: result.details,
      );
    }
    final raw = result.valueOrNull;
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
  discoverWindowsWorkFiles(String folderPath) async {
    if (!_isWindows() || _isAndroid()) {
      throw UnsupportedError(
        'Combined local work file discovery is only supported on Windows.',
      );
    }
    if (IOOverrides.current == null) {
      return Isolate.run(
        () => _discoverWindowsWorkFilesSync(folderPath),
        debugName: 'windows_work_files_discovery',
      );
    }
    return _discoverWindowsWorkFilesSync(folderPath);
  }

  static ({List<Map<String, String>> texts, List<CoverImageReference> images})
  _discoverWindowsWorkFilesSync(String folderPath) {
    final directory = Directory(folderPath);
    if (!directory.existsSync()) {
      throw FileSystemException(
        'Document directory is unavailable.',
        folderPath,
      );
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
        if (isRoot) rethrow;
        continue;
      }
      isRoot = false;
      for (final entity in entries) {
        if (entity is File) {
          final filePath = entity.path;
          if (_windowsImageExtension.hasMatch(filePath)) {
            imageFiles.add(entity);
          } else if (_windowsWorkTextExtensions.contains(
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
              // Skip unreadable or vanished text files.
            }
          }
        } else if (entity is Directory) {
          pendingDirs.add(entity);
        }
      }
    }
    texts.sort(
      (a, b) => a['relativePath']!.toLowerCase().compareTo(
        b['relativePath']!.toLowerCase(),
      ),
    );
    imageFiles.sort(_compareWindowsImages);
    final images = <CoverImageReference>[];
    for (final file in imageFiles) {
      try {
        images.add(
          CoverImageReference(
            displayPath: file.path,
            sourcePath: file.path,
            fileSizeBytes: file.lengthSync(),
          ),
        );
      } on FileSystemException {
        // Skip unreadable or vanished image files.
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

  static Future<List<CoverImageReference>> _discoverWindowsImagesInBackground(
    String rootFolder,
    bool recursive,
    bool preferredOnly,
  ) => Isolate.run(
    () => _discoverWindowsImagesSync(rootFolder, recursive, preferredOnly),
    debugName: 'windows_image_discovery',
  );

  static List<CoverImageReference> _discoverWindowsImagesSync(
    String rootFolder,
    bool recursive,
    bool preferredOnly,
  ) {
    final directory = Directory(rootFolder);
    if (!directory.existsSync()) {
      throw FileSystemException('Image directory is unavailable.', rootFolder);
    }
    final candidates = <File>[];
    final pendingDirs = <Directory>[directory];
    var isRoot = true;
    while (pendingDirs.isNotEmpty) {
      final current = pendingDirs.removeLast();
      final List<FileSystemEntity> entries;
      try {
        entries = current.listSync(followLinks: false);
      } on FileSystemException {
        if (isRoot) rethrow;
        continue;
      }
      final scanningRoot = isRoot;
      isRoot = false;
      final rootTopPriority = <File>[];
      for (final entity in entries) {
        if (entity is File && _windowsImageExtension.hasMatch(entity.path)) {
          candidates.add(entity);
          if (scanningRoot &&
              preferredOnly &&
              _windowsImagePriority(entity.path) <
                  _windowsPreferredCoverNames.length) {
            rootTopPriority.add(entity);
          }
        } else if (recursive && entity is Directory) {
          pendingDirs.add(entity);
        }
      }
      if (rootTopPriority.isNotEmpty) {
        rootTopPriority.sort(_compareWindowsImages);
        for (final file in rootTopPriority) {
          try {
            return <CoverImageReference>[
              CoverImageReference(
                displayPath: file.path,
                sourcePath: file.path,
                fileSizeBytes: file.lengthSync(),
              ),
            ];
          } on FileSystemException {
            // Skip unreadable or vanished image files.
          }
        }
      }
    }
    candidates.sort(_compareWindowsImages);
    final images = <CoverImageReference>[];
    for (final file in candidates) {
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
        // Skip unreadable or vanished image files.
      }
    }
    return images;
  }

  static Future<List<CoverImageReference>> _discoverWindowsImages(
    String rootFolder,
    bool recursive,
    bool preferredOnly,
  ) async {
    final directory = Directory(rootFolder);
    if (!await directory.exists()) {
      throw FileSystemException('Image directory is unavailable.', rootFolder);
    }
    final candidates = <File>[];
    await for (final entity in directory.list(
      recursive: recursive,
      followLinks: false,
    )) {
      if (entity is File && _windowsImageExtension.hasMatch(entity.path)) {
        candidates.add(entity);
      }
    }
    candidates.sort(_compareWindowsImages);
    if (recursive && preferredOnly) {
      final rootTopPriority = candidates
          .where(
            (file) =>
                path.equals(file.parent.path, directory.path) &&
                _windowsImagePriority(file.path) <
                    _windowsPreferredCoverNames.length,
          )
          .toList(growable: false);
      for (final file in rootTopPriority) {
        try {
          return <CoverImageReference>[
            CoverImageReference(
              displayPath: file.path,
              sourcePath: file.path,
              fileSizeBytes: await file.length(),
            ),
          ];
        } on FileSystemException {
          // Skip unreadable or vanished image files.
        }
      }
    }
    final images = <CoverImageReference>[];
    for (final file in candidates) {
      try {
        images.add(
          CoverImageReference(
            displayPath: file.path,
            sourcePath: file.path,
            fileSizeBytes: await file.length(),
          ),
        );
        if (preferredOnly) break;
      } on FileSystemException {
        // Skip unreadable or vanished image files.
      }
    }
    return images;
  }

  static Future<List<Map<String, String>>> _discoverWindowsTextsInBackground(
    String folderPath,
  ) => Isolate.run(
    () => _discoverWindowsTextsSync(folderPath),
    debugName: 'windows_work_text_discovery',
  );

  static List<Map<String, String>> _discoverWindowsTextsSync(
    String folderPath,
  ) {
    final directory = Directory(folderPath);
    if (!directory.existsSync()) {
      throw FileSystemException(
        'Document directory is unavailable.',
        folderPath,
      );
    }
    final texts = <Map<String, String>>[];
    final pendingDirs = <Directory>[directory];
    var isRoot = true;
    while (pendingDirs.isNotEmpty) {
      final current = pendingDirs.removeLast();
      final List<FileSystemEntity> entries;
      try {
        entries = current.listSync(followLinks: false);
      } on FileSystemException {
        if (isRoot) rethrow;
        continue;
      }
      isRoot = false;
      for (final entity in entries) {
        if (entity is File &&
            _windowsWorkTextExtensions.contains(
              path.extension(entity.path).toLowerCase(),
            )) {
          try {
            final relativePath = path
                .relative(entity.path, from: folderPath)
                .replaceAll(r'\', '/');
            texts.add({
              'name': path.basename(entity.path),
              'relativePath': relativePath,
              'path': entity.path,
              'fileSizeBytes': entity.lengthSync().toString(),
            });
          } on FileSystemException {
            // Skip unreadable or vanished text files.
          }
        } else if (entity is Directory) {
          pendingDirs.add(entity);
        }
      }
    }
    texts.sort(
      (a, b) => a['relativePath']!.toLowerCase().compareTo(
        b['relativePath']!.toLowerCase(),
      ),
    );
    return texts;
  }

  static Future<List<Map<String, String>>> _discoverWindowsTexts(
    Directory directory,
    String folderPath,
  ) async {
    final texts = <Map<String, String>>[];
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File &&
          _windowsWorkTextExtensions.contains(
            path.extension(entity.path).toLowerCase(),
          )) {
        try {
          final relativePath = path
              .relative(entity.path, from: folderPath)
              .replaceAll(r'\', '/');
          texts.add({
            'name': path.basename(entity.path),
            'relativePath': relativePath,
            'path': entity.path,
            'fileSizeBytes': (await entity.length()).toString(),
          });
        } on FileSystemException {
          // Skip unreadable or vanished text files.
        }
      }
    }
    texts.sort(
      (a, b) => a['relativePath']!.toLowerCase().compareTo(
        b['relativePath']!.toLowerCase(),
      ),
    );
    return texts;
  }

  Future<Uint8List?> readDocumentBytes(String filePath) async {
    if (!filePath.startsWith('content://')) {
      final file = File(filePath);
      if (!await file.exists()) return null;
      try {
        return await file.readAsBytes();
      } catch (error, stackTrace) {
        AppLogService.warning(
          'read_document_bytes_failed',
          error: error,
          stackTrace: stackTrace,
        );
        return null;
      }
    }
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Uint8List?>(
      FileCacheMethod.readDocumentBytes,
      arguments: <String, Object?>{'path': filePath},
      decode: (value) => value is Uint8List
          ? value
          : (value is List ? Uint8List.fromList(value.cast<int>()) : null),
    );
    return result.valueOrNull;
  }

  Future<bool> stageWorkPdf(String source, String destination) async {
    if (!_isAndroid()) return false;
    final result = await _client.invoke<bool>(
      FileCacheMethod.stageWorkPdf,
      arguments: <String, Object?>{'path': source, 'destination': destination},
      decode: (value) => value == true,
    );
    return result.valueOrNull ?? false;
  }

  Future<void> cancelWorkPdf(String destination) async {
    if (!_isAndroid()) return;
    final result = await _client.invoke<void>(
      FileCacheMethod.cancelWorkPdf,
      arguments: {'destination': destination},
      decode: (_) {},
    );
    _logOptionalFailure(FileCacheMethod.cancelWorkPdf, result);
  }

  Future<String?> resolveTrackCover({
    required String path,
    String? groupKey,
    String? rootFolder,
    bool propagateFailure = false,
  }) async {
    if (_isWindows() && !_isAndroid()) {
      return WindowsMediaTools.instance.extractImage(
        path,
        videoFrame: false,
        propagateFailure: propagateFailure,
      );
    }
    if (!_isAndroid()) return null;
    final result = await _client.invoke<String?>(
      FileCacheMethod.resolveTrackCover,
      arguments: <String, Object?>{
        'path': path,
        'groupKey': groupKey,
        'rootFolder': rootFolder,
      },
      decode: (value) => value as String?,
    );
    if (result is NativeFailure<String?>) {
      if (propagateFailure) {
        throw PlatformException(
          code: result.code,
          message: result.message,
          details: result.details,
        );
      }
      _logOptionalFailure(FileCacheMethod.resolveTrackCover, result);
    }
    return result.valueOrNull;
  }

  Future<String?> resolveVideoFrame({
    required String path,
    int? modifiedAtMs,
  }) async {
    if (_isWindows() && !_isAndroid()) {
      return WindowsMediaTools.instance.extractImage(path, videoFrame: true);
    }
    if (!_isAndroid()) return null;
    final result = await _client.invoke<String?>(
      FileCacheMethod.resolveVideoFrame,
      arguments: <String, Object?>{'path': path, 'modifiedAtMs': ?modifiedAtMs},
      decode: (value) => value as String?,
    );
    if (result is NativeFailure<String?>) {
      _logOptionalFailure(FileCacheMethod.resolveVideoFrame, result);
    }
    return result.valueOrNull;
  }

  Future<Duration?> resolveMediaDuration(
    String mediaPath, {
    bool background = false,
  }) async {
    if (_isWindows() && !_isAndroid()) {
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

  Future<Map<String, Object?>?> resolveTrackSubtitle({
    required String path,
    String? groupKey,
  }) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>?>(
      FileCacheMethod.resolveTrackSubtitle,
      arguments: <String, Object?>{'path': path, 'groupKey': groupKey},
      decode: (value) =>
          value == null ? null : Map<String, Object?>.from(value as Map),
    );
    if (result is NativeFailure<Map<String, Object?>?>) {
      _logOptionalFailure(FileCacheMethod.resolveTrackSubtitle, result);
    }
    return result.valueOrNull;
  }

  Future<bool> writeTrackSubtitle({
    required String path,
    required Uint8List bytes,
  }) async {
    if (!_isAndroid()) return false;
    final result = await _client.invoke<bool>(
      FileCacheMethod.writeTrackSubtitle,
      arguments: <String, Object?>{'path': path, 'bytes': bytes},
      decode: (value) => value as bool,
    );
    return result.valueOrNull ?? false;
  }

  Future<Set<String>> checkTrackSubtitles(
    Map<String, String?> groupKeys,
  ) async {
    if (!_isAndroid() || groupKeys.isEmpty) return const {};
    final result = await _client.invoke<List<String>>(
      FileCacheMethod.checkTrackSubtitles,
      arguments: <String, Object?>{
        'paths': groupKeys.keys.toList(growable: false),
        'groupKeys': groupKeys.values.map((key) => key ?? '').toList(),
      },
      decode: (value) => List<String>.from(value as List),
    );
    if (result is NativeFailure<List<String>>) {
      _logOptionalFailure(FileCacheMethod.checkTrackSubtitles, result);
    }
    return result.valueOrNull?.toSet() ?? const {};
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
    if (!_isAndroid()) throw UnsupportedError('SAF requires Android');
    final result = await _client
        .invoke<List<({String sourcePath, String name})>>(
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
        );
    if (result is NativeFailure<List<({String sourcePath, String name})>>) {
      throw PlatformException(
        code: result.code,
        message: result.message,
        details: result.details,
      );
    }
    return result.valueOrNull ?? const [];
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
    return (
      sourcePath: primary.sourcePath,
      revision: sha256.convert(bytes).toString(),
    );
  }

  Future<String> saveTranscribedSubtitle({
    required String trackPath,
    String? groupKey,
    required Uint8List bytes,
    required PrimarySubtitleRevision expected,
  }) async {
    if (trackPath.startsWith('content://')) {
      if (!_isAndroid()) throw UnsupportedError('SAF requires Android');
      final result = await _client.invoke<String>(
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
      );
      if (result is NativeFailure<String>) {
        throw PlatformException(code: result.code, message: result.message);
      }
      return result.valueOrNull!;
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
      if (!committed && reserved != null) await reserved.delete();
      if (await backup.exists()) {
        if (committed) {
          await backup.delete();
        } else if (primary != null) {
          // Leave the backup available if another writer now owns the name.
          await primary.create(exclusive: true);
          await backup.rename(primary.path);
        }
      }
      if (await temporary.exists()) await temporary.delete();
      await staging.delete();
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
      if (!_isAndroid()) throw UnsupportedError('SAF requires Android');
      final result = await _client.invoke<String>(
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
      );
      if (result is NativeFailure<String>) {
        throw PlatformException(
          code: result.code,
          message: result.message,
          details: result.details,
        );
      }
      return result.valueOrNull;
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
    if (current != null &&
        !path.equals(path.absolute(current.path), path.absolute(destination)) &&
        (source == null ||
            !path.equals(
              path.absolute(current.path),
              path.absolute(source.path),
            )) &&
        !oldFiles.any((file) => path.equals(file.path, current.path))) {
      oldFiles.add(current);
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
      if (committed && await target.exists()) {
        await target.delete();
      }
      for (final entry in staged.entries) {
        await entry.key.rename(entry.value);
      }
      if (await temporary.exists()) await temporary.delete();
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
  }) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<CoverImageReference?>(
      FileCacheMethod.writeFileBytesToFolder,
      arguments: <String, Object?>{
        'folder': folder,
        'name': name,
        'bytes': bytes,
        'mimeType': mimeType,
      },
      decode: CoverImageReference.fromPlatformValue,
    );
    return result.valueOrNull;
  }

  Future<bool?> documentPathExistence(String path) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<bool>(
      FileCacheMethod.documentPathExists,
      arguments: <String, Object?>{'path': path},
      decode: (value) => value as bool,
    );
    return result.valueOrNull;
  }

  Future<bool> documentPathExists(String path) async =>
      (await documentPathExistence(path)) ?? false;

  Future<bool> openContainingFolder(String targetPath) async {
    if (!_isWindows() || _isAndroid()) return false;
    final result = await _client.invoke<bool>(
      FileCacheMethod.openContainingFolder,
      arguments: <String, Object?>{'path': targetPath},
      decode: (value) => value as bool,
    );
    _logOptionalFailure(FileCacheMethod.openContainingFolder, result);
    return result.valueOrNull ?? false;
  }

  Future<String?> resolveDocumentFileSystemPath(String path) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<String?>(
      FileCacheMethod.resolveDocumentFileSystemPath,
      arguments: <String, Object?>{'path': path},
      decode: (value) => value?.toString(),
    );
    final resolved = result.valueOrNull?.trim();
    return resolved == null || resolved.isEmpty ? null : resolved;
  }

  /// Returns the provider's actual relative path, which may differ from the request.
  Future<String?> ensureFolderPath({
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<String?>(
      FileCacheMethod.ensureFolderPath,
      arguments: <String, Object?>{
        'folder': folder,
        'relativePath': relativePath,
        'overwrite': overwrite,
      },
      decode: (value) => value as String?,
    );
    return result.valueOrNull;
  }

  Future<bool> copyFileToFolder({
    required String sourcePath,
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    if (!_isAndroid()) return false;
    final result = await _client.invoke<bool>(
      FileCacheMethod.copyFileToFolder,
      arguments: <String, Object?>{
        'sourcePath': sourcePath,
        'folder': folder,
        'relativePath': relativePath,
        'overwrite': overwrite,
      },
      decode: (value) => value as bool,
    );
    return result.valueOrNull ?? false;
  }

  Future<String?> exportFile({
    required String sourcePath,
    required String fileName,
    required String mimeType,
  }) async {
    if (!_isAndroid()) return Future<String?>.value();
    final result = await _client.invoke<String?>(
      FileCacheMethod.exportFile,
      arguments: <String, Object?>{
        'sourcePath': sourcePath,
        'fileName': fileName,
        'mimeType': mimeType,
      },
      decode: (value) => value as String?,
    );
    return result.valueOrNull;
  }

  Future<bool> deleteDocumentPath(String path) async {
    if (!_isAndroid()) return false;
    final result = await _client.invoke<bool>(
      FileCacheMethod.deleteDocumentPath,
      arguments: <String, Object?>{'path': path},
      decode: (value) => value as bool,
    );
    return result.valueOrNull ?? false;
  }

  Future<StorageUsagePlatformSnapshot?> readStorageUsage() async {
    if (!_isAndroid() && !_isWindows()) return null;
    final result = await _client.invoke<Map<String, Object?>>(
      FileCacheMethod.getStorageUsage,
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
  ) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>?>(
      FileCacheMethod.readJsonDocument,
      arguments: location,
      decode: (Object? value) =>
          value == null ? null : Map<String, Object?>.from(value as Map),
    );
    return result.valueOrNull;
  }

  Future<Map<String, Object?>?> writeJsonDocument({
    required Map<String, Object?> location,
    required Uint8List bytes,
    required String mode,
    String? expectedRevision,
  }) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>?>(
      FileCacheMethod.writeJsonDocument,
      arguments: <String, Object?>{
        ...location,
        'bytes': bytes,
        'mode': mode,
        'expectedRevision': expectedRevision,
      },
      decode: (Object? value) =>
          value == null ? null : Map<String, Object?>.from(value as Map),
    );
    return result.valueOrNull;
  }

  Future<Map<String, Object?>?> deleteJsonDocument({
    required Map<String, Object?> location,
    required String expectedRevision,
  }) async {
    if (!_isAndroid()) return null;
    final result = await _client.invoke<Map<String, Object?>?>(
      FileCacheMethod.deleteJsonDocument,
      arguments: <String, Object?>{
        ...location,
        'expectedRevision': expectedRevision,
      },
      decode: (Object? value) =>
          value == null ? null : Map<String, Object?>.from(value as Map),
    );
    return result.valueOrNull;
  }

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

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/cover_image_format.dart';
import '../../../core/media/path_matcher.dart';
export '../../../core/media/cover_image_format.dart'
    show coverArtworkStoreDirectoryName;

const String coverArtworkStoreIndexFileName = 'index.json';
const String coverArtworkStoreDatabaseFileName = 'index.sqlite';
const int defaultWindowsCoverArtworkMaxDiskBytes = 1024 * 1024 * 1024; // 1 GiB
const int defaultAndroidCoverArtworkMaxDiskBytes = 300 * 1024 * 1024; // 300 MiB
const int _androidGeneratedArtworkVersion = 2;
const Set<String> _indexAuxiliaryFileNames = <String>{
  coverArtworkStoreIndexFileName,
  '$coverArtworkStoreIndexFileName.part',
  coverArtworkStoreDatabaseFileName,
  '$coverArtworkStoreDatabaseFileName-wal',
  '$coverArtworkStoreDatabaseFileName-shm',
  '$coverArtworkStoreDatabaseFileName-journal',
};

enum CoverArtworkNamespace { remote, embedded, generated, legacy }

typedef _ArtifactDelta = ({
  int createdAtMs,
  int lastAccessedMs,
  int sizeBytes,
  bool pinned,
});

typedef _IndexWriteBatch = ({
  String dbPath,
  bool resetAll,
  bool isAndroid,
  int? androidGeneratedVersion,
  Map<String, String> bindingsUpsert,
  List<String> bindingsDelete,
  Map<String, String> aliasesUpsert,
  Map<String, _ArtifactDelta> artifactsUpsert,
  List<String> artifactsDelete,
  Map<String, int> accessTouches,
});

typedef _StoredDiskResult = ({
  String outputPath,
  bool created,
  int sizeBytes,
  (String, int, int, int)? fingerprint,
  String? computedStem,
});

String _canonicalLogicalKey(String value) {
  for (final prefix in const [
    'folder:',
    'track:',
    'native:',
    'embedded:',
    'video:',
  ]) {
    if (!value.startsWith(prefix)) continue;
    final source = value.substring(prefix.length);
    if (source.startsWith('remote-cover:')) return value;
    final fingerprintAt = source.indexOf('|');
    var videoAt = -1;
    if (prefix == 'video:') {
      final lastColon = source.lastIndexOf(':');
      if (lastColon > 0) {
        videoAt = source.lastIndexOf(':', lastColon - 1);
      }
    }
    final suffixAt = fingerprintAt >= 0 ? fingerprintAt : videoAt;
    final sourcePath = suffixAt < 0 ? source : source.substring(0, suffixAt);
    if (sourcePath.startsWith('windows:') ||
        sourcePath.startsWith('file:') ||
        (sourcePath.startsWith('content:') &&
            !sourcePath.startsWith('content://'))) {
      return value;
    }
    return '$prefix${PathMatcher.equivalenceKey(sourcePath)}${suffixAt < 0 ? '' : source.substring(suffixAt)}';
  }
  return value;
}

/// Owns durable cover files, a fast synchronous in-memory lookup index, and an
/// incremental SQLite metadata store (`index.sqlite`) with automatic LRU disk
/// budget enforcement.
final class CoverArtworkStore {
  CoverArtworkStore({
    Future<Directory> Function()? persistentDirectory,
    Future<Directory> Function()? temporaryDirectory,
    bool Function()? isAndroid,
    DateTime Function()? now,
    int? maxDiskBytes,
  }) : _persistentDirectory =
           persistentDirectory ?? getApplicationSupportDirectory,
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _isAndroid = isAndroid ?? (() => Platform.isAndroid),
       _now = now ?? DateTime.now,
       _maxDiskBytesOverride = maxDiskBytes;

  final Future<Directory> Function() _persistentDirectory;
  final Future<Directory> Function() _temporaryDirectory;
  final bool Function() _isAndroid;
  final DateTime Function() _now;
  final int? _maxDiskBytesOverride;
  Directory? _androidTemporaryDirectory;
  Map<String, String> _bindings = <String, String>{};
  Map<String, String> _legacyAliases = <String, String>{};
  // Only new artifacts are eligible. Zero permanently protects authored paths,
  // including references retained by old sidecars or database backups.
  Map<String, int> _managedArtifacts = <String, int>{};
  Map<String, int> _artifactSizes = <String, int>{};
  Map<String, int> _artifactLastAccessed = <String, int>{};
  int _estimatedManagedBytes = 0;

  // Incremental delta queues flushed inside one SQLite transaction per commit.
  bool _dirtyReset = false;
  final Map<String, String> _dirtyBindingsUpsert = <String, String>{};
  final Set<String> _dirtyBindingsDelete = <String>{};
  final Map<String, String> _dirtyAliasesUpsert = <String, String>{};
  final Map<String, _ArtifactDelta> _dirtyArtifactsUpsert =
      <String, _ArtifactDelta>{};
  final Set<String> _dirtyArtifactsDelete = <String>{};
  final Map<String, int> _dirtyAccessTouches = <String, int>{};

  final Map<String, int> _pendingReferences = <String, int>{};
  static const int _maxAccessedArtifacts = 1024;
  static const int _trimmedAccessedArtifacts = 256;
  final Set<String> _accessedArtifacts = <String>{};
  final Set<Future<void>> _activeFileWrites = <Future<void>>{};
  final Map<String, Future<_StoredDiskResult?>> _inFlightFilePrepares = {};
  Future<void>? _initializeFuture;
  Future<void> _operations = Future<void>.value();
  Completer<void>? _pendingCommit;
  int _pendingBatchSize = 0;
  int _queuedOperations = 0;
  int _activeCoalescedPrepares = 0;
  final Set<String> _activeStagedPrepares = <String>{};
  int _partSequence = 0;
  bool _indexDirty = false;
  bool _budgetEnforceScheduled = false;
  late Directory _root;
  late File _legacyIndex;
  late File _databaseFile;
  bool _initialized = false;
  int _clearEpoch = 0;
  int _indexWriteCount = 0;

  @visibleForTesting
  int get indexWriteCountForTest => _indexWriteCount;

  @visibleForTesting
  bool failNextIndexWriteForTest = false;

  bool get isInitialized => _initialized;

  String? get rootPath => _initialized ? _root.path : null;

  int get maxDiskBytes =>
      _maxDiskBytesOverride ??
      (_isAndroid()
          ? defaultAndroidCoverArtworkMaxDiskBytes
          : defaultWindowsCoverArtworkMaxDiskBytes);

  int get estimatedManagedBytes => _estimatedManagedBytes;

  Future<void> initialize() {
    final inFlight = _initializeFuture;
    if (inFlight != null) return inFlight;
    late final Future<void> load;
    load = _load().onError((error, stackTrace) {
      if (identical(_initializeFuture, load)) _initializeFuture = null;
      Error.throwWithStackTrace(
        error ?? StateError('Cover artwork store initialization failed.'),
        stackTrace,
      );
    });
    _initializeFuture = load;
    return load;
  }

  Future<void> _load() async {
    final support = await _persistentDirectory();
    _root = Directory(path.join(support.path, coverArtworkStoreDirectoryName));
    _legacyIndex = File(path.join(_root.path, coverArtworkStoreIndexFileName));
    _databaseFile = File(
      path.join(_root.path, coverArtworkStoreDatabaseFileName),
    );
    await _root.create(recursive: true);
    final android = _isAndroid();
    if (android) _androidTemporaryDirectory = await _temporaryDirectory();
    final rootPath = _root.path;
    final dbPath = _databaseFile.path;
    final legacyPath = _legacyIndex.path;
    final nowMs = _now().millisecondsSinceEpoch;

    _LoadedCoverStoreState runLoad() => _loadCoverStoreDatabase(
      rootPath: rootPath,
      dbPath: dbPath,
      legacyJsonPath: legacyPath,
      android: android,
      nowMs: nowMs,
    );

    final shouldOffload =
        IOOverrides.current == null &&
        !Platform.environment.containsKey('FLUTTER_TEST');
    final loaded = shouldOffload ? await Isolate.run(runLoad) : runLoad();

    _bindings = loaded.bindings;
    _legacyAliases = loaded.aliases;
    _managedArtifacts = loaded.managed;
    _artifactSizes = loaded.sizes;
    _artifactLastAccessed = loaded.lastAccessed;
    _recomputeEstimatedManagedBytes();
    _clearDirtyQueues();
    _initialized = true;
  }

  static final RegExp _legacyTempCoverNamePattern = RegExp(
    r'^(cover|video_frame)_-?[0-9]{1,10}\.[a-zA-Z]+$',
  );
  static final RegExp _androidVersionSegmentPattern = RegExp(
    r'^android-v[0-9]+$',
  );
  static final RegExp _unsafeFileNameChars = RegExp(r'[^a-zA-Z0-9._-]');

  // Old derived files stay on disk because an explicit selection may own them.
  bool isObsoleteAndroidAutomaticPath(String value) {
    if (!_isAndroid() || !_initialized || _isUri(value)) return false;
    if (path.isWithin(_root.path, value)) {
      final parts = path.split(path.relative(value, from: _root.path));
      return parts.length > 1 &&
          const ['generated', 'embedded', 'legacy'].contains(parts.first) &&
          parts[1] != 'android-v$_androidGeneratedArtworkVersion';
    }
    final temporary = _androidTemporaryDirectory;
    if (temporary == null || !path.isWithin(temporary.path, value)) {
      return false;
    }
    final parts = path.split(path.relative(value, from: temporary.path));
    if (parts.isEmpty) return false;
    if (parts.first == 'video_frames' || parts.first == 'embedded_covers') {
      return true;
    }
    return parts.first == 'doujin_audio_covers' &&
        _legacyTempCoverNamePattern.hasMatch(path.basename(value));
  }

  String? resolvedPath(String logicalKey) {
    if (!_initialized || logicalKey.isEmpty) return null;
    final stored = _bindings[_canonicalLogicalKey(logicalKey)];
    final resolved = stored == null ? null : _absoluteValue(stored);
    if (resolved != null) _rememberAccess(resolved);
    return resolved;
  }

  Iterable<String> logicalKeysForPath(String resolvedPath) => _bindings.entries
      .where(
        (entry) => PathMatcher.equalsNormalized(
          _absoluteValue(entry.value),
          resolvedPath,
        ),
      )
      .map((entry) => entry.key);

  Future<void> discardUnreadableArtifact(
    String value, {
    Iterable<String> keys = const [],
  }) {
    final epoch = _clearEpoch;
    return _enqueue<void>(() async {
      if (epoch != _clearEpoch || !_initialized) return;
      var changed = false;
      if (path.isWithin(_root.path, value)) {
        final file = File(value);
        if (await file.exists()) await file.delete();
        final relKey = _artifactRelativePath(value);
        if (relKey != null && _managedArtifacts.containsKey(relKey)) {
          _removeArtifactTracking(relKey, value);
          changed = true;
        }
      }
      for (final key in keys) {
        changed = _removeBinding(_canonicalLogicalKey(key)) || changed;
      }
      if (changed) await _persistIndex();
    });
  }

  Future<bool> isRebuildablePath(String value) async {
    await initialize();
    if (_isUri(value)) return false;
    if (path.isWithin(_root.path, value)) return true;
    if (path.isWithin(
      path.join(_root.parent.path, 'portable_card_covers'),
      value,
    )) {
      return false;
    }
    final temporary = await _temporaryDirectory();
    return path.isWithin(temporary.path, value) ||
        path.isWithin(path.join(_root.parent.path, 'remote_covers'), value);
  }

  Future<String?> validatedPath(String logicalKey) async {
    logicalKey = _canonicalLogicalKey(logicalKey);
    final stored = _bindings[logicalKey];
    final epoch = _clearEpoch;
    final resolved = await _validResolvedValue(stored);
    if (epoch != _clearEpoch || _bindings[logicalKey] != stored) return null;
    if (stored != null && resolved == null) {
      if (_removeBinding(logicalKey)) {
        await _enqueue<void>(_persistIndex);
      }
    }
    if (resolved != null) _rememberAccess(resolved);
    return resolved;
  }

  Future<String?> validatedArtifact(
    CoverArtworkNamespace namespace,
    String fileName,
  ) async {
    if (!_initialized || fileName.isEmpty) return null;
    final epoch = _clearEpoch;
    final candidate = _artifactFile(namespace, fileName);
    final usable = await _isUsableCoverFile(candidate.path);
    if (usable) _rememberAccess(candidate.path);
    return epoch == _clearEpoch && usable ? candidate.path : null;
  }

  String? resolveStoredPath(String? storedPath) {
    if (!_initialized) return null;
    final value = storedPath?.trim();
    if (value == null || value.isEmpty) return null;
    if (_isUri(value)) return value;
    final migrated = _legacyAliases[_legacyAliasKey(value)];
    return migrated == null ? value : _absoluteValue(migrated);
  }

  static Future<String> _sha256HexAsync(Uint8List bytes) {
    if (bytes.length < 4096 || IOOverrides.current != null) {
      return Future<String>.value(sha256.convert(bytes).toString());
    }
    return Isolate.run(
      () => sha256.convert(bytes).toString(),
      debugName: 'cover_artwork_sha256',
    );
  }

  Future<String?> putBytes({
    required String logicalKey,
    required List<int> bytes,
    CoverArtworkNamespace namespace = CoverArtworkNamespace.generated,
    String? fileStem,
  }) {
    if (logicalKey.isEmpty || bytes.isEmpty) return Future<String?>.value();
    final epoch = _clearEpoch;
    return _enqueue<String?>(() async {
      await initialize();
      if (epoch != _clearEpoch) return null;
      final stem =
          fileStem ??
          await _sha256HexAsync(
            bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
          );
      final output = _artifactFile(namespace, '$stem.image');
      var artifactRecorded = false;
      if (!await _isUsableCoverFile(output.path)) {
        final existed = await output.exists();
        await _writeBytes(output, bytes);
        if (!existed) {
          artifactRecorded = _recordCreatedArtifact(
            output,
            sizeBytes: bytes.length,
          );
        }
      }
      return _commitBinding(logicalKey, output.path, artifactRecorded);
    }, coalesce: true);
  }

  Future<({File file, IOSink sink, void Function() release})?> openStagingWrite({
    CoverArtworkNamespace namespace = CoverArtworkNamespace.remote,
  }) async {
    final epoch = _clearEpoch;
    final done = Completer<void>();
    _activeFileWrites.add(done.future);
    String? stagedPath;
    var released = false;
    void release() {
      if (released) return;
      released = true;
      _activeFileWrites.remove(done.future);
      if (stagedPath != null && _activeStagedPrepares.remove(stagedPath)) {
        _activeCoalescedPrepares--;
        _flushPendingCommitIfIdle();
      }
      done.complete();
    }

    try {
      await initialize();
      if (epoch != _clearEpoch) {
        release();
        return null;
      }
      final outputDir = Directory(_namespaceDirectoryPath(namespace));
      await outputDir.create(recursive: true);
      if (epoch != _clearEpoch) {
        release();
        return null;
      }
      final stagingFile = File(
        path.join(outputDir.path, 'staging_${++_partSequence}.part'),
      );
      final sink = stagingFile.openWrite();
      stagedPath = stagingFile.path;
      _activeStagedPrepares.add(stagedPath);
      _activeCoalescedPrepares++;
      return (file: stagingFile, sink: sink, release: release);
    } catch (_) {
      release();
      rethrow;
    }
  }

  Future<String?> commitStagedFile({
    required String logicalKey,
    required File stagedFile,
    required String fileStem,
    CoverArtworkNamespace namespace = CoverArtworkNamespace.remote,
  }) {
    if (logicalKey.isEmpty || fileStem.isEmpty) {
      return Future<String?>.value();
    }
    if (_activeStagedPrepares.remove(stagedFile.path)) {
      _activeCoalescedPrepares--;
    }
    final epoch = _clearEpoch;
    return _enqueue<String?>(() async {
      await initialize();
      if (epoch != _clearEpoch) {
        await _deleteQuietly(stagedFile);
        return null;
      }
      final output = _artifactFile(namespace, '$fileStem.image');
      var artifactRecorded = false;
      if (!await _isUsableCoverFile(output.path)) {
        final existed = await output.exists();
        final stagedStat = await stagedFile.stat();
        final sizeBytes = stagedStat.size > 0 ? stagedStat.size : 0;
        try {
          await _replaceFileFromPart(
            stagedFile,
            output,
            tolerateConcurrentCover: true,
          );
        } finally {
          await _deleteQuietly(stagedFile);
        }
        if (!existed) {
          artifactRecorded = _recordCreatedArtifact(
            output,
            sizeBytes: sizeBytes,
          );
        }
      } else {
        await _deleteQuietly(stagedFile);
      }
      return _commitBinding(logicalKey, output.path, artifactRecorded);
    }, coalesce: true);
  }

  Future<String?> putFile({
    required String logicalKey,
    required String sourcePath,
    CoverArtworkNamespace namespace = CoverArtworkNamespace.generated,
    String? fileStem,
    bool moveSource = false,
  }) async {
    final epoch = _clearEpoch;
    _activeCoalescedPrepares++;
    var enteredQueue = false;
    try {
      await initialize();
      if (epoch != _clearEpoch) return null;
      final outputDir = _namespaceDirectoryPath(namespace);
      final prepareKey =
          '$epoch|${namespace.name}|${fileStem ?? ''}|'
          '${namespace == CoverArtworkNamespace.embedded ? '' : logicalKey}|'
          '${PathMatcher.equivalenceKey(sourcePath)}';
      final storedResult = await _inFlightFilePrepares.putIfAbsent(prepareKey, () {
        late final Future<_StoredDiskResult?> task;
        task = _trackFileWrite(() async {
          if (epoch != _clearEpoch) return null;
          final partId = ++_partSequence;
          return _runStoreCoverFileOnDisk(
            logicalKey: logicalKey,
            sourcePath: sourcePath,
            outputDirectoryPath: outputDir,
            namespace: namespace,
            fileStem: fileStem,
            knownHashes: null,
            partId: partId,
            moveSource: moveSource,
          );
        }).whenComplete(() {
          if (identical(_inFlightFilePrepares[prepareKey], task)) {
            _inFlightFilePrepares.remove(prepareKey);
          }
        });
        return task;
      });
      if (storedResult == null || epoch != _clearEpoch) return null;
      enteredQueue = true;
      _activeCoalescedPrepares--;
      return await _enqueue<String?>(() async {
        if (epoch != _clearEpoch) return null;
        var artifactRecorded = false;
        if (storedResult.created) {
          artifactRecorded = _recordCreatedArtifact(
            File(storedResult.outputPath),
            sizeBytes: storedResult.sizeBytes,
          );
        }
        return _commitBinding(
          logicalKey,
          storedResult.outputPath,
          artifactRecorded,
        );
      }, coalesce: true);
    } finally {
      if (!enteredQueue) {
        _activeCoalescedPrepares--;
        _flushPendingCommitIfIdle();
      }
    }
  }

  /// A directory discovery commits its bindings with one durable SQLite
  /// transaction. Hash reuse is limited to this batch and its source revisions.
  Future<List<String?>> putFiles(
    List<({String logicalKey, String sourcePath})> sources, {
    CoverArtworkNamespace namespace = CoverArtworkNamespace.embedded,
    bool Function()? shouldCancel,
  }) async {
    final epoch = _clearEpoch;
    await initialize();
    final results = List<String?>.filled(sources.length, null);
    if (sources.isEmpty || epoch != _clearEpoch) {
      return results;
    }
    final outputDir = _namespaceDirectoryPath(namespace);
    final prepared =
        <({String logicalKey, String outputPath, bool created, int sizeBytes})>[];
    await _trackFileWrite(() async {
      final useBatchIsolate =
          IOOverrides.current == null &&
          (shouldCancel == null ? sources.length > 1 : sources.length > 8);
      if (useBatchIsolate) {
        final chunkSize = shouldCancel == null ? sources.length : 16;
        final knownHashes = <(String, int, int, int), String>{};
        for (var start = 0; start < sources.length; start += chunkSize) {
          if (epoch != _clearEpoch || (shouldCancel?.call() ?? false)) break;
          final end = start + chunkSize < sources.length
              ? start + chunkSize
              : sources.length;
          final chunk = sources.sublist(start, end);
          final partIdBase = _partSequence;
          _partSequence += chunk.length;
          final batch = await _runStoreCoverFilesBatchOnDisk(
            sources: chunk,
            outputDirectoryPath: outputDir,
            namespace: namespace,
            knownHashes: knownHashes,
            partIdBase: partIdBase,
          );
          if (epoch != _clearEpoch || (shouldCancel?.call() ?? false)) break;
          for (final failure in batch.failures) {
            AppLogService.warning(
              'cover_artwork_batch_source_failed path=${failure.sourcePath}',
              error: failure.error,
            );
          }
          knownHashes.addAll(batch.newHashes);
          for (final item in batch.items) {
            final index = start + item.index;
            results[index] = item.outputPath;
            prepared.add((
              logicalKey: item.logicalKey,
              outputPath: item.outputPath,
              created: item.created,
              sizeBytes: item.sizeBytes,
            ));
          }
        }
        return;
      }

      final hashes = <(String, int, int, int), String>{};
      for (var index = 0; index < sources.length; index++) {
        if (epoch != _clearEpoch || (shouldCancel?.call() ?? false)) break;
        final source = sources[index];
        String? output;
        var created = false;
        var sizeBytes = 0;
        try {
          if (_isUri(source.sourcePath)) {
            output = source.sourcePath;
          } else {
            final partId = ++_partSequence;
            final stored = await _runStoreCoverFileOnDisk(
              logicalKey: source.logicalKey,
              sourcePath: source.sourcePath,
              outputDirectoryPath: outputDir,
              namespace: namespace,
              fileStem: null,
              knownHashes: hashes.isEmpty ? null : hashes,
              partId: partId,
              moveSource: false,
            );
            if (stored != null) {
              output = stored.outputPath;
              created = stored.created;
              sizeBytes = stored.sizeBytes;
              if (stored.fingerprint != null && stored.computedStem != null) {
                hashes[stored.fingerprint!] = stored.computedStem!;
              }
            }
          }
        } on FileSystemException catch (error, stackTrace) {
          AppLogService.warning(
            'cover_artwork_batch_source_failed path=${source.sourcePath}',
            error: error,
            stackTrace: stackTrace,
          );
        }
        if (epoch != _clearEpoch || (shouldCancel?.call() ?? false)) break;
        if (output == null) continue;
        results[index] = output;
        prepared.add((
          logicalKey: source.logicalKey,
          outputPath: output,
          created: created,
          sizeBytes: sizeBytes,
        ));
      }
    });
    if (epoch != _clearEpoch) {
      return List<String?>.filled(sources.length, null);
    }
    if (prepared.isEmpty) return results;
    return _enqueue(() async {
      if (epoch != _clearEpoch) {
        return List<String?>.filled(sources.length, null);
      }
      var changed = false;
      try {
        for (final item in prepared) {
          if (item.created) {
            changed =
                _recordCreatedArtifact(
                  File(item.outputPath),
                  sizeBytes: item.sizeBytes,
                ) ||
                changed;
          }
          final key = _canonicalLogicalKey(item.logicalKey);
          final stored = _storedValue(item.outputPath);
          if (_setBinding(key, stored)) {
            changed = true;
          }
        }
      } finally {
        if (changed) {
          await _persistIndex();
          _scheduleDiskBudgetCheckIfNeeded();
        }
      }
      return results;
    });
  }

  Future<T> _trackFileWrite<T>(Future<T> Function() action) {
    final done = Completer<void>();
    _activeFileWrites.add(done.future);
    return action().whenComplete(() {
      _activeFileWrites.remove(done.future);
      done.complete();
    });
  }

  static Future<
    ({
      List<
        ({
          int index,
          String logicalKey,
          String outputPath,
          bool created,
          int sizeBytes,
        })
      >
      items,
      Map<(String, int, int, int), String> newHashes,
      List<({String sourcePath, String error})> failures,
    })
  >
  _runStoreCoverFilesBatchOnDisk({
    required List<({String logicalKey, String sourcePath})> sources,
    required String outputDirectoryPath,
    required CoverArtworkNamespace namespace,
    required Map<(String, int, int, int), String> knownHashes,
    required int partIdBase,
  }) => Isolate.run(
    () => _storeCoverFilesBatchOnDisk(
      sources: sources,
      outputDirectoryPath: outputDirectoryPath,
      namespace: namespace,
      knownHashes: knownHashes,
      partIdBase: partIdBase,
    ),
  );

  static Future<_StoredDiskResult?> _runStoreCoverFileOnDisk({
    required String logicalKey,
    required String sourcePath,
    required String outputDirectoryPath,
    required CoverArtworkNamespace namespace,
    required String? fileStem,
    required Map<(String, int, int, int), String>? knownHashes,
    required int partId,
    required bool moveSource,
  }) {
    Future<_StoredDiskResult?> run() => _storeCoverFileOnDisk(
      logicalKey: logicalKey,
      sourcePath: sourcePath,
      outputDirectoryPath: outputDirectoryPath,
      namespace: namespace,
      fileStem: fileStem,
      knownHashes: knownHashes,
      partId: partId,
      moveSource: moveSource,
    );
    return IOOverrides.current != null ? run() : Isolate.run(run);
  }

  String _namespaceDirectoryPath(CoverArtworkNamespace namespace) =>
      path.joinAll([
        _root.path,
        namespace.name,
        if (_isAndroid() && namespace != CoverArtworkNamespace.remote)
          'android-v$_androidGeneratedArtworkVersion',
      ]);

  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _prefixedSha256StemPattern = RegExp(
    r'^(?:cover|video_frame|embedded)_([0-9a-f]{64})$',
  );

  static String? _sha256HexStem(String stem) {
    final lower = stem.toLowerCase();
    if (lower.length == 64 && _sha256HexPattern.hasMatch(lower)) return lower;
    final match = _prefixedSha256StemPattern.firstMatch(lower);
    return match?.group(1);
  }

  Future<void> bind(String logicalKey, String resolvedPath) {
    if (logicalKey.isEmpty || resolvedPath.isEmpty) return Future<void>.value();
    final epoch = _clearEpoch;
    return _enqueue<void>(() async {
      await initialize();
      if (epoch != _clearEpoch) return;
      final key = _canonicalLogicalKey(logicalKey);
      final stored = _storedValue(resolvedPath);
      if (!_setBinding(key, stored)) return;
      await _persistIndex();
    }, coalesce: true);
  }

  bool get hasBindings => _bindings.isNotEmpty;

  Future<void> invalidate(Iterable<String> logicalKeys) {
    if (!_initialized) return Future<void>.value();
    var changed = false;
    for (final key in logicalKeys) {
      changed = _removeBinding(_canonicalLogicalKey(key)) || changed;
    }
    return changed ? _enqueue<void>(_persistIndex) : Future<void>.value();
  }

  Future<void> invalidateMatching(
    Iterable<String> logicalKeys, {
    bool Function(String trackIdentity)? trackIdentityMatches,
  }) {
    if (!_initialized || _bindings.isEmpty) return Future<void>.value();
    var changed = false;
    for (final key in logicalKeys) {
      changed = _removeBinding(_canonicalLogicalKey(key)) || changed;
    }
    if (trackIdentityMatches != null && _bindings.isNotEmpty) {
      final matched = <String>[];
      for (final key in _bindings.keys) {
        if (!key.startsWith('track:')) continue;
        final source = key.substring('track:'.length);
        final pipeAt = source.indexOf('|');
        final identity = pipeAt < 0 ? source : source.substring(0, pipeAt);
        if (trackIdentityMatches(identity)) matched.add(key);
      }
      for (final key in matched) {
        changed = _removeBinding(key) || changed;
      }
    }
    return changed ? _enqueue<void>(_persistIndex) : Future<void>.value();
  }

  /// Commit this before persisting a user/backup reference to a store artifact.
  Future<void> preserveReference(String value) {
    if (!isStoreArtifactPath(value)) return Future<void>.value();
    final resolved = resolveStoredPath(value) ?? value;
    final reference = _referenceKey(resolved);
    final epoch = _clearEpoch;
    _pendingReferences.update(
      reference,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    return _enqueue<void>(() async {
      await initialize();
      if (epoch != _clearEpoch) {
        throw StateError(
          'Cover storage changed before preserving a reference.',
        );
      }
      final key = _artifactRelativePath(resolveStoredPath(value) ?? value);
      if (key == null) return;
      // An already-dispatched delete may finish before this queued pin runs.
      // Refuse the selection rather than persist a reference to a removed file.
      final fullPath = path.join(_root.path, key);
      if (!await _isUsableCoverFile(fullPath)) {
        throw FileSystemException(
          'Selected cover is no longer available.',
          value,
        );
      }
      if (_managedArtifacts[key] == 0) return;
      final previousCreated = _managedArtifacts[key];
      final previousAccessed = _artifactLastAccessed[key];
      final sizeBytes = _artifactSizes[key] ?? await _safeFileSize(fullPath);
      final nowMs = _now().millisecondsSinceEpoch;
      _setArtifactTracking(
        key,
        createdAtMs: 0,
        lastAccessedMs: previousAccessed ?? nowMs,
        sizeBytes: sizeBytes,
        pinned: true,
      );
      try {
        await _persistIndex(immediate: true);
      } catch (_) {
        if (previousCreated == null) {
          _removeArtifactTracking(key, fullPath);
        } else {
          _setArtifactTracking(
            key,
            createdAtMs: previousCreated,
            lastAccessedMs: previousAccessed ?? previousCreated,
            sizeBytes: sizeBytes,
            pinned: previousCreated == 0,
          );
        }
        rethrow;
      }
    }).whenComplete(() {
      final count = _pendingReferences[reference]!;
      if (count == 1) {
        _pendingReferences.remove(reference);
      } else {
        _pendingReferences[reference] = count - 1;
      }
    });
  }

  Future<int> collectOrphanedArtifacts({
    Iterable<String> retainedPaths = const [],
    bool Function()? shouldCancel,
  }) {
    final epoch = _clearEpoch;
    return _enqueue<int>(() async {
      await initialize();
      bool cancelled() =>
          epoch != _clearEpoch || (shouldCancel?.call() ?? false);
      if (cancelled() || !await _isPlainDirectory(_root.path)) return 0;
      final cutoff = _now().subtract(const Duration(days: 1));
      final retained = <String>{
        ..._bindings.values.map(
          (value) => _referenceKey(_absoluteValue(value)),
        ),
        ..._legacyAliases.values.map(
          (value) => _referenceKey(_absoluteValue(value)),
        ),
        ...retainedPaths.map(_referenceKey),
      };
      var deletedBytes = 0;
      var changed = false;
      try {
        for (final entry in _managedArtifacts.entries.toList()) {
          if (cancelled()) break;
          if (entry.value == 0 ||
              entry.value >= cutoff.millisecondsSinceEpoch) {
            continue;
          }
          final absolute = path.join(_root.path, entry.key);
          if (_artifactRelativePath(absolute) != entry.key) continue;
          if (!await _hasPlainParentChain(absolute) || cancelled()) continue;
          if (await FileSystemEntity.type(absolute, followLinks: false) !=
              FileSystemEntityType.file) {
            continue;
          }
          final file = File(absolute);
          final stat = await file.stat();
          if (stat.modified.isAfter(cutoff) || cancelled()) continue;
          final reference = _referenceKey(absolute);
          // A selection can begin while an earlier cleanup is awaiting I/O.
          if (_managedArtifacts[entry.key] == 0 ||
              _pendingReferences.containsKey(reference) ||
              _accessedArtifacts.contains(reference) ||
              retained.contains(reference)) {
            continue;
          }
          await file.delete();
          deletedBytes += stat.size;
          _removeArtifactTracking(entry.key, absolute);
          changed = true;
        }
        if (!cancelled()) {
          final budgetDeleted = await _enforceDiskBudgetLocked(
            retainedPaths: retainedPaths,
            cancelled: cancelled,
          );
          if (budgetDeleted > 0) {
            deletedBytes += budgetDeleted;
            changed = true;
          }
        }
      } finally {
        if (changed || _dirtyAccessTouches.isNotEmpty) {
          await _persistIndex();
        }
      }
      return deletedBytes;
    });
  }

  /// Evicts oldest non-pinned managed cache artifacts (by `last_accessed_ms`)
  /// when total managed disk usage exceeds [maxDiskBytes], down to 85% budget.
  Future<int> enforceDiskBudget({
    Iterable<String> retainedPaths = const [],
    bool Function()? shouldCancel,
  }) {
    final epoch = _clearEpoch;
    return _enqueue<int>(() async {
      await initialize();
      bool cancelled() =>
          epoch != _clearEpoch || (shouldCancel?.call() ?? false);
      if (cancelled() || !await _isPlainDirectory(_root.path)) return 0;
      var deletedBytes = 0;
      try {
        deletedBytes = await _enforceDiskBudgetLocked(
          retainedPaths: retainedPaths,
          cancelled: cancelled,
        );
      } finally {
        if (deletedBytes > 0 || _dirtyAccessTouches.isNotEmpty) {
          await _persistIndex();
        }
      }
      return deletedBytes;
    });
  }

  Future<int> _enforceDiskBudgetLocked({
    required Iterable<String> retainedPaths,
    required bool Function() cancelled,
  }) async {
    final limit = maxDiskBytes;
    if (limit <= 0 || _estimatedManagedBytes <= limit) return 0;
    final targetBytes = (limit * 85) ~/ 100;
    final protected = <String>{
      ..._legacyAliases.values.map(
        (value) => _referenceKey(_absoluteValue(value)),
      ),
      ...retainedPaths.map(_referenceKey),
    };
    final candidates = <({String key, int accessedMs, int createdMs})>[];
    for (final entry in _managedArtifacts.entries) {
      if (entry.value == 0) continue; // Pinned / authored artwork.
      candidates.add((
        key: entry.key,
        accessedMs: _artifactLastAccessed[entry.key] ?? entry.value,
        createdMs: entry.value,
      ));
    }
    candidates.sort((a, b) {
      final byAccess = a.accessedMs.compareTo(b.accessedMs);
      if (byAccess != 0) return byAccess;
      final byCreate = a.createdMs.compareTo(b.createdMs);
      if (byCreate != 0) return byCreate;
      return a.key.compareTo(b.key);
    });

    var deletedBytes = 0;
    final evictedRefs = <String>{};
    for (final candidate in candidates) {
      if (cancelled() || _estimatedManagedBytes <= targetBytes) break;
      final key = candidate.key;
      if (_managedArtifacts[key] == 0) continue;
      final absolute = path.join(_root.path, key);
      if (_artifactRelativePath(absolute) != key) continue;
      final reference = _referenceKey(absolute);
      if (_pendingReferences.containsKey(reference) ||
          protected.contains(reference)) {
        continue;
      }
      if (!await _hasPlainParentChain(absolute) || cancelled()) continue;
      final type = await FileSystemEntity.type(absolute, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        _removeArtifactTracking(key, absolute);
        evictedRefs.add(reference);
        continue;
      }
      if (type != FileSystemEntityType.file) continue;
      final file = File(absolute);
      final stat = await file.stat();
      if (_managedArtifacts[key] == 0 ||
          _pendingReferences.containsKey(reference) ||
          cancelled()) {
        continue;
      }
      try {
        await file.delete();
      } on FileSystemException {
        continue;
      }
      deletedBytes += stat.size;
      _removeArtifactTracking(key, absolute);
      evictedRefs.add(reference);
    }

    if (evictedRefs.isNotEmpty) {
      final staleBindings = <String>[
        for (final entry in _bindings.entries)
          if (evictedRefs.contains(_referenceKey(_absoluteValue(entry.value))))
            entry.key,
      ];
      for (final logicalKey in staleBindings) {
        _removeBinding(logicalKey);
      }
    }
    return deletedBytes;
  }

  Future<bool> _hasPlainParentChain(String absolute) async {
    var parent = path.dirname(absolute);
    while (!PathMatcher.equalsNormalized(parent, _root.path)) {
      if (!await _isPlainDirectory(parent)) return false;
      final next = path.dirname(parent);
      if (next == parent) return false;
      parent = next;
    }
    return true;
  }

  void _scheduleDiskBudgetCheckIfNeeded() {
    if (_budgetEnforceScheduled ||
        maxDiskBytes <= 0 ||
        _estimatedManagedBytes <= maxDiskBytes) {
      return;
    }
    _budgetEnforceScheduled = true;
    unawaited(
      enforceDiskBudget()
          .catchError((Object error, StackTrace stackTrace) {
            AppLogService.warning(
              'cover_artwork_budget_eviction_failed',
              error: error,
              stackTrace: stackTrace,
            );
            return 0;
          })
          .whenComplete(() {
            _budgetEnforceScheduled = false;
          }),
    );
  }

  void trimMemory() {
    while (_accessedArtifacts.length > _trimmedAccessedArtifacts) {
      _accessedArtifacts.remove(_accessedArtifacts.first);
    }
  }

  bool _recordCreatedArtifact(File file, {int? sizeBytes}) {
    final key = _artifactRelativePath(file.path);
    if (key == null) return false;
    if (_managedArtifacts.containsKey(key)) return false;
    final nowMs = _now().millisecondsSinceEpoch;
    final resolvedSize = sizeBytes ?? _safeFileSizeSync(file.path);
    _setArtifactTracking(
      key,
      createdAtMs: nowMs,
      lastAccessedMs: nowMs,
      sizeBytes: resolvedSize,
      pinned: false,
    );
    return true;
  }

  void _rememberAccess(String value) {
    final key = _artifactRelativePath(value);
    if (key != null && (_managedArtifacts[key] ?? 0) > 0) {
      final nowMs = _now().millisecondsSinceEpoch;
      _artifactLastAccessed[key] = nowMs;
      _dirtyAccessTouches[key] = nowMs;
      final reference = _referenceKey(value);
      _accessedArtifacts.remove(reference);
      _accessedArtifacts.add(reference);
      while (_accessedArtifacts.length > _maxAccessedArtifacts) {
        _accessedArtifacts.remove(_accessedArtifacts.first);
      }
    }
  }

  static bool isStoreArtifactPath(String value) =>
      !value.contains('://') &&
      value.toLowerCase().endsWith('.image') &&
      path
          .split(value)
          .any((part) => part.toLowerCase() == coverArtworkStoreDirectoryName);

  String? _artifactRelativePath(String value) {
    if (_isUri(value) || !path.isWithin(_root.path, value)) return null;
    final original = path.relative(value, from: _root.path);
    final relative = Platform.isWindows ? original.toLowerCase() : original;
    final parts = path.split(relative);
    if ((parts.length != 2 && parts.length != 3) ||
        !CoverArtworkNamespace.values.any((item) => item.name == parts.first) ||
        (parts.length == 3 &&
            !_androidVersionSegmentPattern.hasMatch(parts[1])) ||
        !parts.last.endsWith('.image')) {
      return null;
    }
    return relative;
  }

  String _referenceKey(String value) => PathMatcher.equivalenceKey(value);

  Future<bool> _isPlainDirectory(String value) async =>
      await FileSystemEntity.type(value, followLinks: false) ==
      FileSystemEntityType.directory;

  Future<int> migrateLegacyCaches({bool Function()? shouldCancel}) {
    return _enqueue<int>(() async {
      await initialize();
      final temp = await _temporaryDirectory();
      final support = await _persistentDirectory();
      final legacyRemoteDir = Directory(path.join(support.path, 'remote_covers'));
      final roots = <({Directory directory, bool remote, bool deleteAfter})>[
        (
          directory: Directory(path.join(temp.path, 'notification_covers')),
          remote: true,
          deleteAfter: false,
        ),
        (
          directory: legacyRemoteDir,
          remote: true,
          deleteAfter: true,
        ),
        for (final name in const <String>[
          'embedded_covers',
          'video_frames',
          'doujin_audio_covers',
        ])
          (
            directory: Directory(path.join(temp.path, name)),
            remote: false,
            deleteAfter: false,
          ),
      ];
      var migrated = 0;
      for (final root in roots) {
        if (shouldCancel?.call() == true) break;
        if (_isAndroid() && !root.remote) continue;
        if (!await root.directory.exists()) continue;
        var rootCancelled = false;
        await for (final entity in root.directory.list(
          recursive: true,
          followLinks: false,
        )) {
          if (shouldCancel?.call() == true) {
            rootCancelled = true;
            break;
          }
          if (entity is! File || entity.path.endsWith('.part')) continue;
          final aliasKey = _legacyAliasKey(entity.path);
          if (await _validResolvedValue(_legacyAliases[aliasKey]) != null) {
            continue;
          }
          final namespace = root.remote
              ? CoverArtworkNamespace.remote
              : CoverArtworkNamespace.legacy;
          final outputName = root.remote
              ? path.basename(entity.path)
              : '${sha256.convert(utf8.encode(path.normalize(entity.path)))}.image';
          final output = _artifactFile(namespace, outputName);
          if (!await _isUsableCoverFile(output.path)) {
            await _copyCoverFile(entity, output, partId: ++_partSequence);
          }
          _setLegacyAlias(aliasKey, _storedValue(output.path));
          migrated++;
        }
        if (root.deleteAfter &&
            !rootCancelled &&
            await FileSystemEntity.type(
                  root.directory.path,
                  followLinks: false,
                ) ==
                FileSystemEntityType.directory) {
          if (migrated > 0) await _persistIndex(immediate: true);
          try {
            await root.directory.delete(recursive: true);
          } on FileSystemException catch (error, stackTrace) {
            AppLogService.warning(
              'cover_artwork_legacy_remote_cleanup_failed',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
      }
      if (migrated > 0) await _persistIndex();
      return migrated;
    });
  }

  Future<int> clear() {
    _clearEpoch++;
    return _enqueue<int>(() async {
      await initialize();
      while (_activeFileWrites.isNotEmpty) {
        await Future.wait(_activeFileWrites.toList(growable: false));
      }
      final deletedBytes = await _artifactBytes(_root);
      if (await _root.exists()) await _root.delete(recursive: true);
      // Legacy remote files are reconstructible artwork too. Leaving them here
      // would let post-clear migration repopulate the store from stale files.
      final legacy = Directory(path.join(_root.parent.path, 'remote_covers'));
      final legacyBytes = await _artifactBytes(legacy);
      if (await FileSystemEntity.type(legacy.path, followLinks: false) ==
          FileSystemEntityType.directory) {
        await legacy.delete(recursive: true);
      }
      _bindings.clear();
      _legacyAliases.clear();
      _managedArtifacts.clear();
      _artifactSizes.clear();
      _artifactLastAccessed.clear();
      _accessedArtifacts.clear();
      _estimatedManagedBytes = 0;
      _clearDirtyQueues();
      _dirtyReset = true;
      await _root.create(recursive: true);
      await _persistIndex(immediate: true);
      return deletedBytes + legacyBytes;
    });
  }

  Future<T> _enqueue<T>(
    Future<T> Function() operation, {
    bool coalesce = false,
  }) {
    final precedingCommit = coalesce ? null : _pendingCommit;
    if (!coalesce) {
      _pendingCommit = null;
      _pendingBatchSize = 0;
    }
    final commit = _pendingCommit ??= Completer<void>();
    // Bound how long callers wait if other producers keep adding artwork.
    final closesBatch = !coalesce || ++_pendingBatchSize == 32;
    if (closesBatch) {
      _pendingCommit = null;
      _pendingBatchSize = 0;
    }
    _queuedOperations++;
    final result = _operations.then((_) async {
      // Bulk import, maintenance and authored references are barriers: earlier
      // small writes must finish before the potentially long operation starts.
      if (precedingCommit != null) await _commitIndex(precedingCommit);
      try {
        return await operation();
      } finally {
        _queuedOperations--;
        if (closesBatch ||
            (_queuedOperations == 0 && _activeCoalescedPrepares == 0)) {
          if (identical(_pendingCommit, commit)) {
            _pendingCommit = null;
            _pendingBatchSize = 0;
          }
          await _commitIndex(commit);
        }
      }
    });
    _operations = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        AppLogService.warning(
          'cover_artwork_store_operation_failed',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
    // The operation queue can advance without committing SQLite for each cover,
    // while callers still observe a durable commit before completion.
    return Future.wait<Object?>([
      result,
      commit.future,
    ]).then((values) => values.first as T);
  }

  void _flushPendingCommitIfIdle() {
    if (_queuedOperations != 0 ||
        _activeCoalescedPrepares != 0 ||
        _pendingCommit == null) {
      return;
    }
    final commit = _pendingCommit!;
    _pendingCommit = null;
    _pendingBatchSize = 0;
    _operations = _operations.then((_) => _commitIndex(commit));
  }

  Future<void> _commitIndex(Completer<void> commit) async {
    if (commit.isCompleted) return;
    try {
      if (_indexDirty) await _writeIndex();
      commit.complete();
    } catch (error, stackTrace) {
      commit.completeError(error, stackTrace);
    }
  }

  Future<String> _commitBinding(
    String logicalKey,
    String outputPath,
    bool artifactRecorded,
  ) async {
    final key = _canonicalLogicalKey(logicalKey);
    final stored = _storedValue(outputPath);
    if (_setBinding(key, stored) || artifactRecorded) {
      await _persistIndex();
      if (artifactRecorded) _scheduleDiskBudgetCheckIfNeeded();
    }
    return outputPath;
  }

  bool _setBinding(String canonicalKey, String storedPath) {
    if (_bindings[canonicalKey] == storedPath) return false;
    _bindings[canonicalKey] = storedPath;
    _dirtyBindingsDelete.remove(canonicalKey);
    _dirtyBindingsUpsert[canonicalKey] = storedPath;
    return true;
  }

  bool _removeBinding(String canonicalKey) {
    if (_bindings.remove(canonicalKey) == null) return false;
    _dirtyBindingsUpsert.remove(canonicalKey);
    _dirtyBindingsDelete.add(canonicalKey);
    return true;
  }

  void _setLegacyAlias(String aliasKey, String storedPath) {
    if (_legacyAliases[aliasKey] == storedPath) return;
    _legacyAliases[aliasKey] = storedPath;
    _dirtyAliasesUpsert[aliasKey] = storedPath;
  }

  void _setArtifactTracking(
    String relKey, {
    required int createdAtMs,
    required int lastAccessedMs,
    required int sizeBytes,
    required bool pinned,
  }) {
    final prevCreated = _managedArtifacts[relKey];
    final prevSize = _artifactSizes[relKey] ?? 0;
    if (prevCreated != null && prevCreated > 0) {
      _estimatedManagedBytes = (_estimatedManagedBytes - prevSize).clamp(
        0,
        1 << 62,
      );
    }
    _managedArtifacts[relKey] = pinned ? 0 : createdAtMs;
    _artifactSizes[relKey] = sizeBytes;
    _artifactLastAccessed[relKey] = lastAccessedMs;
    if (!pinned && createdAtMs > 0) {
      _estimatedManagedBytes += sizeBytes;
    }
    _dirtyArtifactsDelete.remove(relKey);
    _dirtyAccessTouches.remove(relKey);
    _dirtyArtifactsUpsert[relKey] = (
      createdAtMs: pinned ? 0 : createdAtMs,
      lastAccessedMs: lastAccessedMs,
      sizeBytes: sizeBytes,
      pinned: pinned,
    );
  }

  void _removeArtifactTracking(String relKey, String absolutePath) {
    final prevCreated = _managedArtifacts.remove(relKey);
    final prevSize = _artifactSizes.remove(relKey) ?? 0;
    _artifactLastAccessed.remove(relKey);
    _accessedArtifacts.remove(_referenceKey(absolutePath));
    if (prevCreated != null && prevCreated > 0) {
      _estimatedManagedBytes = (_estimatedManagedBytes - prevSize).clamp(
        0,
        1 << 62,
      );
    }
    _dirtyArtifactsUpsert.remove(relKey);
    _dirtyAccessTouches.remove(relKey);
    _dirtyArtifactsDelete.add(relKey);
  }

  void _recomputeEstimatedManagedBytes() {
    var total = 0;
    for (final entry in _managedArtifacts.entries) {
      if (entry.value > 0) {
        total += _artifactSizes[entry.key] ?? 0;
      }
    }
    _estimatedManagedBytes = total;
  }

  void _clearDirtyQueues() {
    _dirtyReset = false;
    _dirtyBindingsUpsert.clear();
    _dirtyBindingsDelete.clear();
    _dirtyAliasesUpsert.clear();
    _dirtyArtifactsUpsert.clear();
    _dirtyArtifactsDelete.clear();
    _dirtyAccessTouches.clear();
  }

  bool get _hasDirtyIndexChanges =>
      _dirtyReset ||
      _dirtyBindingsUpsert.isNotEmpty ||
      _dirtyBindingsDelete.isNotEmpty ||
      _dirtyAliasesUpsert.isNotEmpty ||
      _dirtyArtifactsUpsert.isNotEmpty ||
      _dirtyArtifactsDelete.isNotEmpty ||
      _dirtyAccessTouches.isNotEmpty;

  File _artifactFile(CoverArtworkNamespace namespace, String fileName) => File(
    path.join(_namespaceDirectoryPath(namespace), _safeFileName(fileName)),
  );

  Future<void> _writeBytes(File output, List<int> bytes) => _writeAtomicPart(
    output,
    (partial) => partial.writeAsBytes(bytes, flush: true),
  );

  Future<void> _persistIndex({bool immediate = false}) async {
    _indexDirty = true;
    if (immediate || _queuedOperations == 0) await _writeIndex();
  }

  Future<void> _writeIndex() async {
    if (!_hasDirtyIndexChanges) {
      _indexDirty = false;
      return;
    }
    if (failNextIndexWriteForTest) {
      failNextIndexWriteForTest = false;
      throw FileSystemException(
        'Injected cover index write failure.',
        _databaseFile.path,
      );
    }
    await _root.create(recursive: true);
    final batch = (
      dbPath: _databaseFile.path,
      resetAll: _dirtyReset,
      isAndroid: _isAndroid(),
      androidGeneratedVersion: _isAndroid()
          ? _androidGeneratedArtworkVersion
          : null,
      bindingsUpsert: Map<String, String>.of(_dirtyBindingsUpsert),
      bindingsDelete: _dirtyBindingsDelete.toList(growable: false),
      aliasesUpsert: Map<String, String>.of(_dirtyAliasesUpsert),
      artifactsUpsert: Map<String, _ArtifactDelta>.of(_dirtyArtifactsUpsert),
      artifactsDelete: _dirtyArtifactsDelete.toList(growable: false),
      accessTouches: Map<String, int>.of(_dirtyAccessTouches),
    );
    final opCount =
        batch.bindingsUpsert.length +
        batch.bindingsDelete.length +
        batch.aliasesUpsert.length +
        batch.artifactsUpsert.length +
        batch.artifactsDelete.length +
        batch.accessTouches.length;
    if (IOOverrides.current == null && opCount > 64) {
      await Isolate.run(() => _applyCoverIndexWriteBatch(batch));
    } else {
      _applyCoverIndexWriteBatch(batch);
    }
    _indexWriteCount++;
    _clearDirtyQueues();
    _indexDirty = false;
  }

  Future<String?> _validResolvedValue(String? stored) async {
    if (stored == null || stored.isEmpty) return null;
    final value = _absoluteValue(stored);
    return _isUri(value) || await _isUsableCoverFile(value) ? value : null;
  }

  String _storedValue(String value) =>
      !_isUri(value) && path.isWithin(_root.path, value)
      ? path.relative(value, from: _root.path)
      : value;

  String _absoluteValue(String value) => _isUri(value) || path.isAbsolute(value)
      ? value
      : path.join(_root.path, value);

  bool _isUri(String value) => value.contains('://');

  String _legacyAliasKey(String value) =>
      sha256.convert(utf8.encode(path.normalize(value))).toString();

  String _safeFileName(String value) =>
      value.replaceAll(_unsafeFileNameChars, '_');

  Future<int> _artifactBytes(Directory directory) async {
    if (!await directory.exists()) return 0;
    var total = 0;
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File &&
          !_indexAuxiliaryFileNames.contains(path.basename(entity.path))) {
        try {
          total += await entity.length();
        } catch (error, stackTrace) {
          AppLogService.warning(
            'cover_artwork_store_size_read_failed path=${entity.path}',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    }
    return total;
  }
}

// ---------------------------------------------------------------------------
// SQLite Index Helpers (run inside background Isolate or locally in tests)
// ---------------------------------------------------------------------------

typedef _LoadedCoverStoreState = ({
  Map<String, String> bindings,
  Map<String, String> aliases,
  Map<String, int> managed,
  Map<String, int> sizes,
  Map<String, int> lastAccessed,
});

sqlite.Database _openCoverIndexDb(String dbPath) {
  final db = sqlite.sqlite3.open(dbPath);
  db.execute('PRAGMA busy_timeout = 5000');
  db.execute('PRAGMA journal_mode = WAL');
  db.execute('PRAGMA synchronous = NORMAL');
  db.execute('PRAGMA temp_store = MEMORY');
  db.execute('''
    CREATE TABLE IF NOT EXISTS cover_meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )
  ''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS cover_bindings (
      logical_key TEXT PRIMARY KEY,
      stored_path TEXT NOT NULL
    )
  ''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS cover_legacy_aliases (
      alias_key TEXT PRIMARY KEY,
      stored_path TEXT NOT NULL
    )
  ''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS cover_artifacts (
      relative_path TEXT PRIMARY KEY,
      created_at_ms INTEGER NOT NULL,
      last_accessed_ms INTEGER NOT NULL,
      size_bytes INTEGER NOT NULL DEFAULT 0,
      pinned INTEGER NOT NULL DEFAULT 0
    )
  ''');
  db.execute('''
    CREATE INDEX IF NOT EXISTS idx_cover_artifacts_lru
      ON cover_artifacts (pinned, last_accessed_ms ASC, created_at_ms ASC)
  ''');
  return db;
}

void _deleteCorruptCoverDbFiles(String dbPath) {
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final file = File('$dbPath$suffix');
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } on FileSystemException {
        // Best-effort recovery for corrupted local cache index.
      }
    }
  }
}

_LoadedCoverStoreState _loadCoverStoreDatabase({
  required String rootPath,
  required String dbPath,
  required String legacyJsonPath,
  required bool android,
  required int nowMs,
}) {
  sqlite.Database openOrRecreate() {
    try {
      return _openCoverIndexDb(dbPath);
    } on sqlite.SqliteException {
      _deleteCorruptCoverDbFiles(dbPath);
      return _openCoverIndexDb(dbPath);
    }
  }

  final db = openOrRecreate();
  try {
    final legacyFile = File(legacyJsonPath);
    if (legacyFile.existsSync()) {
      _CoverIndex migrated;
      try {
        migrated = _decodeCoverIndex(
          legacyFile.readAsStringSync(),
          rootPath,
          android,
        );
      } catch (_) {
        migrated = _decodeCoverIndex(null, rootPath, android);
      }
      db.execute('BEGIN IMMEDIATE');
      try {
        final upsertBinding = db.prepare(
          'INSERT OR REPLACE INTO cover_bindings (logical_key, stored_path) VALUES (?, ?)',
        );
        final upsertAlias = db.prepare(
          'INSERT OR REPLACE INTO cover_legacy_aliases (alias_key, stored_path) VALUES (?, ?)',
        );
        final upsertArtifact = db.prepare(
          'INSERT OR REPLACE INTO cover_artifacts '
          '(relative_path, created_at_ms, last_accessed_ms, size_bytes, pinned) '
          'VALUES (?, ?, ?, ?, ?)',
        );
        try {
          for (final entry in migrated.bindings.entries) {
            upsertBinding.execute([entry.key, entry.value]);
          }
          for (final entry in migrated.aliases.entries) {
            upsertAlias.execute([entry.key, entry.value]);
          }
          for (final entry in migrated.managed.entries) {
            final created = entry.value;
            final pinned = created == 0 ? 1 : 0;
            final fullPath = path.join(rootPath, entry.key);
            final sizeBytes = _safeFileSizeSync(fullPath);
            upsertArtifact.execute([
              entry.key,
              created,
              created > 0 ? created : nowMs,
              sizeBytes,
              pinned,
            ]);
          }
          if (android) {
            db.execute(
              'INSERT OR REPLACE INTO cover_meta (key, value) VALUES (?, ?)',
              ['android_generated_version', '$_androidGeneratedArtworkVersion'],
            );
          }
        } finally {
          upsertBinding.close();
          upsertAlias.close();
          upsertArtifact.close();
        }
        db.execute('COMMIT');
      } catch (_) {
        try {
          db.execute('ROLLBACK');
        } catch (_) {
          // SQLite may have already rolled back on certain errors.
        }
        rethrow;
      }
      for (final file in [legacyFile, File('$legacyJsonPath.part')]) {
        if (file.existsSync()) {
          try {
            file.deleteSync();
          } on FileSystemException {
            // Ignore cleanup failure for retired legacy index file.
          }
        }
      }
    }

    final bindings = <String, String>{};
    var bindingsChanged = false;
    for (final row in db.select(
      'SELECT logical_key, stored_path FROM cover_bindings',
    )) {
      final rawKey = row['logical_key'] as String;
      final storedPath = row['stored_path'] as String;
      final canonical = _canonicalLogicalKey(rawKey);
      if (canonical != rawKey) bindingsChanged = true;
      bindings[canonical] = storedPath;
    }

    if (android) {
      final metaRows = db.select(
        'SELECT value FROM cover_meta WHERE key = ?',
        const ['android_generated_version'],
      );
      final storedVersion = metaRows.isEmpty
          ? 0
          : int.tryParse(metaRows.first['value'] as String? ?? '') ?? 0;
      if (storedVersion != _androidGeneratedArtworkVersion) {
        final removedKeys = <String>[];
        bindings.removeWhere((key, value) {
          final shouldRemove = _isStaleAndroidAutomaticBinding(
            key,
            value,
            rootPath,
          );
          if (shouldRemove) removedKeys.add(key);
          return shouldRemove;
        });
        db.execute('BEGIN IMMEDIATE');
        try {
          if (removedKeys.isNotEmpty) {
            final del = db.prepare(
              'DELETE FROM cover_bindings WHERE logical_key = ?',
            );
            try {
              for (final key in removedKeys) {
                del.execute([key]);
              }
            } finally {
              del.close();
            }
          }
          db.execute(
            'INSERT OR REPLACE INTO cover_meta (key, value) VALUES (?, ?)',
            ['android_generated_version', '$_androidGeneratedArtworkVersion'],
          );
          db.execute('COMMIT');
        } catch (_) {
          try {
            db.execute('ROLLBACK');
          } catch (_) {
            // SQLite may have already rolled back on certain errors.
          }
          rethrow;
        }
      }
    }

    if (bindingsChanged) {
      db.execute('BEGIN IMMEDIATE');
      try {
        db.execute('DELETE FROM cover_bindings');
        final ins = db.prepare(
          'INSERT OR REPLACE INTO cover_bindings (logical_key, stored_path) VALUES (?, ?)',
        );
        try {
          for (final entry in bindings.entries) {
            ins.execute([entry.key, entry.value]);
          }
        } finally {
          ins.close();
        }
        db.execute('COMMIT');
      } catch (_) {
        try {
          db.execute('ROLLBACK');
        } catch (_) {
          // SQLite may have already rolled back on certain errors.
        }
        rethrow;
      }
    }

    final aliases = <String, String>{
      for (final row in db.select(
        'SELECT alias_key, stored_path FROM cover_legacy_aliases',
      ))
        row['alias_key'] as String: row['stored_path'] as String,
    };

    final managed = <String, int>{};
    final sizes = <String, int>{};
    final lastAccessed = <String, int>{};
    for (final row in db.select(
      'SELECT relative_path, created_at_ms, last_accessed_ms, size_bytes, pinned '
      'FROM cover_artifacts',
    )) {
      final relPath = row['relative_path'] as String;
      final pinned = (row['pinned'] as int? ?? 0) != 0;
      final created = pinned ? 0 : (row['created_at_ms'] as int? ?? 0);
      managed[relPath] = created;
      sizes[relPath] = row['size_bytes'] as int? ?? 0;
      lastAccessed[relPath] = row['last_accessed_ms'] as int? ?? created;
    }

    return (
      bindings: bindings,
      aliases: aliases,
      managed: managed,
      sizes: sizes,
      lastAccessed: lastAccessed,
    );
  } finally {
    db.close();
  }
}

void _applyCoverIndexWriteBatch(_IndexWriteBatch batch) {
  final db = _openCoverIndexDb(batch.dbPath);
  try {
    db.execute('BEGIN IMMEDIATE');
    try {
      if (batch.resetAll) {
        db.execute('DELETE FROM cover_bindings');
        db.execute('DELETE FROM cover_legacy_aliases');
        db.execute('DELETE FROM cover_artifacts');
      }
      if (batch.androidGeneratedVersion != null) {
        db.execute(
          'INSERT OR REPLACE INTO cover_meta (key, value) VALUES (?, ?)',
          ['android_generated_version', '${batch.androidGeneratedVersion}'],
        );
      }
      if (batch.bindingsDelete.isNotEmpty) {
        final stmt = db.prepare(
          'DELETE FROM cover_bindings WHERE logical_key = ?',
        );
        try {
          for (final key in batch.bindingsDelete) {
            stmt.execute([key]);
          }
        } finally {
          stmt.close();
        }
      }
      if (batch.bindingsUpsert.isNotEmpty) {
        final stmt = db.prepare(
          'INSERT OR REPLACE INTO cover_bindings (logical_key, stored_path) VALUES (?, ?)',
        );
        try {
          for (final entry in batch.bindingsUpsert.entries) {
            stmt.execute([entry.key, entry.value]);
          }
        } finally {
          stmt.close();
        }
      }
      if (batch.aliasesUpsert.isNotEmpty) {
        final stmt = db.prepare(
          'INSERT OR REPLACE INTO cover_legacy_aliases (alias_key, stored_path) VALUES (?, ?)',
        );
        try {
          for (final entry in batch.aliasesUpsert.entries) {
            stmt.execute([entry.key, entry.value]);
          }
        } finally {
          stmt.close();
        }
      }
      if (batch.artifactsDelete.isNotEmpty) {
        final stmt = db.prepare(
          'DELETE FROM cover_artifacts WHERE relative_path = ?',
        );
        try {
          for (final key in batch.artifactsDelete) {
            stmt.execute([key]);
          }
        } finally {
          stmt.close();
        }
      }
      if (batch.artifactsUpsert.isNotEmpty) {
        final stmt = db.prepare(
          'INSERT OR REPLACE INTO cover_artifacts '
          '(relative_path, created_at_ms, last_accessed_ms, size_bytes, pinned) '
          'VALUES (?, ?, ?, ?, ?)',
        );
        try {
          for (final entry in batch.artifactsUpsert.entries) {
            final v = entry.value;
            stmt.execute([
              entry.key,
              v.createdAtMs,
              v.lastAccessedMs,
              v.sizeBytes,
              v.pinned ? 1 : 0,
            ]);
          }
        } finally {
          stmt.close();
        }
      }
      if (batch.accessTouches.isNotEmpty) {
        final stmt = db.prepare(
          'UPDATE cover_artifacts SET last_accessed_ms = ? '
          'WHERE relative_path = ? AND last_accessed_ms < ?',
        );
        try {
          for (final entry in batch.accessTouches.entries) {
            stmt.execute([entry.value, entry.key, entry.value]);
          }
        } finally {
          stmt.close();
        }
      }
      db.execute('COMMIT');
    } catch (_) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {
        // SQLite may have already rolled back on certain errors.
      }
      rethrow;
    }
  } finally {
    db.close();
  }
}

bool _isStaleAndroidAutomaticBinding(
  String key,
  String value,
  String rootPath,
) {
  final uri = value.contains('://');
  final resolved = uri || path.isAbsolute(value)
      ? value
      : path.join(rootPath, value);
  return const [
        'video:',
        'native:',
        'embedded:',
        'track:',
        'folder:',
        'source-image:',
      ].any(key.startsWith) &&
      !key.contains('remote-cover:') &&
      !uri &&
      !path.isWithin(path.join(rootPath, 'remote'), resolved) &&
      !path.isWithin(
        path.join(path.dirname(rootPath), 'portable_card_covers'),
        resolved,
      );
}

int _safeFileSizeSync(String filePath) {
  try {
    final stat = File(filePath).statSync();
    return stat.type == FileSystemEntityType.file && stat.size > 0
        ? stat.size
        : 0;
  } on FileSystemException {
    return 0;
  }
}

Future<int> _safeFileSize(String filePath) async {
  try {
    final stat = await File(filePath).stat();
    return stat.type == FileSystemEntityType.file && stat.size > 0
        ? stat.size
        : 0;
  } on FileSystemException {
    return 0;
  }
}

Future<_StoredDiskResult?> _storeCoverFileOnDisk({
  required String logicalKey,
  required String sourcePath,
  required String outputDirectoryPath,
  required CoverArtworkNamespace namespace,
  required String? fileStem,
  required Map<(String, int, int, int), String>? knownHashes,
  required int partId,
  required bool moveSource,
}) async {
  final source = File(sourcePath);
  final stat = await source.stat();
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) return null;
  final fingerprint = (
    PathMatcher.equivalenceKey(sourcePath),
    stat.size,
    stat.modified.microsecondsSinceEpoch,
    stat.changed.microsecondsSinceEpoch,
  );
  final String stem;
  String? computedStem;
  if (fileStem != null) {
    stem = fileStem;
  } else if (namespace == CoverArtworkNamespace.embedded) {
    final existingStem = CoverArtworkStore._sha256HexStem(
      path.basenameWithoutExtension(sourcePath),
    );
    if (existingStem != null) {
      stem = existingStem;
    } else {
      final cached = knownHashes?[fingerprint];
      if (cached != null) {
        stem = cached;
      } else {
        stem = (await sha256.bind(source.openRead()).first).toString();
        computedStem = stem;
      }
    }
  } else {
    stem = sha256
        .convert(
          utf8.encode(
            namespace == CoverArtworkNamespace.generated
                ? logicalKey
                : '$logicalKey|${stat.size}|${stat.modified.millisecondsSinceEpoch}',
          ),
        )
        .toString();
  }
  final safeName = '$stem.image'.replaceAll(
    CoverArtworkStore._unsafeFileNameChars,
    '_',
  );
  final output = File(path.join(outputDirectoryPath, safeName));
  var created = false;
  if (!await _isUsableCoverFile(output.path)) {
    final existed = await output.exists();
    if (moveSource) {
      await _moveOrCopyCoverFile(source, output, partId: partId);
    } else {
      await _copyCoverFile(source, output, partId: partId);
    }
    created = !existed;
  } else if (moveSource &&
      !PathMatcher.equalsNormalized(source.path, output.path)) {
    await _deleteQuietly(source);
  }
  return (
    outputPath: output.path,
    created: created,
    sizeBytes: stat.size,
    fingerprint: fingerprint,
    computedStem: computedStem,
  );
}

Future<
  ({
    List<
      ({
        int index,
        String logicalKey,
        String outputPath,
        bool created,
        int sizeBytes,
      })
    >
    items,
    Map<(String, int, int, int), String> newHashes,
    List<({String sourcePath, String error})> failures,
  })
>
_storeCoverFilesBatchOnDisk({
  required List<({String logicalKey, String sourcePath})> sources,
  required String outputDirectoryPath,
  required CoverArtworkNamespace namespace,
  required Map<(String, int, int, int), String> knownHashes,
  required int partIdBase,
}) async {
  final hashes = Map<(String, int, int, int), String>.of(knownHashes);
  final newHashes = <(String, int, int, int), String>{};
  final items =
      <
        ({
          int index,
          String logicalKey,
          String outputPath,
          bool created,
          int sizeBytes,
        })
      >[];
  final failures = <({String sourcePath, String error})>[];
  for (var index = 0; index < sources.length; index++) {
    final source = sources[index];
    try {
      if (source.sourcePath.contains('://')) {
        items.add((
          index: index,
          logicalKey: source.logicalKey,
          outputPath: source.sourcePath,
          created: false,
          sizeBytes: 0,
        ));
        continue;
      }
      final stored = await _storeCoverFileOnDisk(
        logicalKey: source.logicalKey,
        sourcePath: source.sourcePath,
        outputDirectoryPath: outputDirectoryPath,
        namespace: namespace,
        fileStem: null,
        knownHashes: hashes,
        partId: partIdBase + index + 1,
        moveSource: false,
      );
      if (stored == null) continue;
      if (stored.fingerprint != null && stored.computedStem != null) {
        hashes[stored.fingerprint!] = stored.computedStem!;
        newHashes[stored.fingerprint!] = stored.computedStem!;
      }
      items.add((
        index: index,
        logicalKey: source.logicalKey,
        outputPath: stored.outputPath,
        created: stored.created,
        sizeBytes: stored.sizeBytes,
      ));
    } on FileSystemException catch (error) {
      failures.add((sourcePath: source.sourcePath, error: error.toString()));
    }
  }
  return (items: items, newHashes: newHashes, failures: failures);
}

Future<bool> _isUsableCoverFile(String value) async {
  try {
    final stat = await File(value).stat();
    return stat.type == FileSystemEntityType.file && stat.size > 0;
  } on FileSystemException {
    return false;
  }
}

Future<void> _deleteQuietly(File file) async {
  if (!await file.exists()) return;
  try {
    await file.delete();
  } on FileSystemException {
    // Ignore cleanup races on temporary staging files.
  }
}

Future<void> _replaceFileFromPart(
  File partial,
  File output, {
  bool tolerateConcurrentCover = false,
}) async {
  if (await output.exists()) {
    try {
      await output.delete();
    } on PathNotFoundException {
      if (!tolerateConcurrentCover) rethrow;
    }
  }
  try {
    await partial.rename(output.path);
  } on FileSystemException {
    if (!tolerateConcurrentCover) rethrow;
    if (await _isUsableCoverFile(output.path)) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
    if (!await _isUsableCoverFile(output.path)) rethrow;
  }
}

Future<void> _writeAtomicPart(
  File output,
  Future<void> Function(File partial) write, {
  int? partId,
  bool skipIfUsable = false,
  bool tolerateConcurrentCover = false,
}) async {
  await output.parent.create(recursive: true);
  final partial = File(
    partId == null ? '${output.path}.part' : '${output.path}.$partId.part',
  );
  try {
    await write(partial);
    if (skipIfUsable && await _isUsableCoverFile(output.path)) return;
    await _replaceFileFromPart(
      partial,
      output,
      tolerateConcurrentCover: tolerateConcurrentCover,
    );
  } finally {
    await _deleteQuietly(partial);
  }
}

Future<void> _moveOrCopyCoverFile(
  File source,
  File output, {
  required int partId,
}) async {
  await output.parent.create(recursive: true);
  try {
    await _replaceFileFromPart(source, output, tolerateConcurrentCover: true);
    return;
  } on FileSystemException {
    // Cross-volume rename (EXDEV / ERROR_NOT_SAME_DEVICE): fall back to atomic
    // copy and remove the ephemeral temp source afterwards.
  }
  await _copyCoverFile(source, output, partId: partId);
  await _deleteQuietly(source);
}

Future<void> _copyCoverFile(
  File source,
  File output, {
  required int partId,
}) => _writeAtomicPart(
  output,
  (partial) => source.openRead().pipe(partial.openWrite()),
  partId: partId,
  skipIfUsable: true,
  tolerateConcurrentCover: true,
);

typedef _CoverIndex = ({
  Map<String, String> bindings,
  Map<String, String> aliases,
  Map<String, int> managed,
  bool changed,
});

_CoverIndex _decodeCoverIndex(String? payload, String rootPath, bool android) {
  final raw = payload == null ? null : json.decode(payload);
  final hasValidHeader =
      raw is Map && (raw['version'] == 1 || raw['version'] == 2);
  final decoded = hasValidHeader ? raw : const <String, Object?>{};
  Map<String, String> stringMap(Object? value) => value is Map
      ? <String, String>{
          for (final entry in value.entries)
            if (entry.key.toString().isNotEmpty &&
                (entry.value?.toString() ?? '').isNotEmpty)
              entry.key.toString(): entry.value.toString(),
        }
      : <String, String>{};
  var changed = payload != null && !hasValidHeader;
  final bindings = <String, String>{};
  for (final entry in stringMap(decoded['bindings']).entries) {
    final key = _canonicalLogicalKey(entry.key);
    if (key != entry.key) changed = true;
    bindings[key] = entry.value;
  }
  final generatedVersion = decoded['androidGeneratedVersion'];
  if (android &&
      (generatedVersion is num ? generatedVersion.toInt() : 0) !=
          _androidGeneratedArtworkVersion) {
    bindings.removeWhere(
      (key, value) => _isStaleAndroidAutomaticBinding(key, value, rootPath),
    );
    changed = true;
  }
  final managed = decoded['managedArtifacts'];
  return (
    bindings: bindings,
    aliases: stringMap(decoded['legacyAliases']),
    managed: <String, int>{
      if (managed is Map)
        for (final entry in managed.entries)
          if (entry.key is String &&
              entry.value is int &&
              (entry.value as int) >= 0)
            entry.key as String: entry.value as int,
    },
    changed: changed,
  );
}

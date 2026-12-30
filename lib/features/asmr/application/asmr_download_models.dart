import 'dart:collection';

import 'package:path/path.dart' as path;

import '../../../core/immutable_collections.dart';
import '../../../core/media/path_matcher.dart';
import '../domain/asmr_download.dart';
import '../domain/asmr_models.dart';

enum AsmrDownloadTaskStatus {
  idle,
  preparing,
  downloading,
  paused,
  completed,
  failed,
}

class AsmrDownloadTaskSnapshot {
  factory AsmrDownloadTaskSnapshot({
    required AsmrWork work,
    required String destinationRoot,
    required String workFolderName,
    String? requestedWorkFolderName,
    required AsmrDownloadConflictPolicy conflictPolicy,
    bool saveMetadata = true,
    bool saveCover = false,
    int automaticFileRetryCount = kMaxAsmrDownloadRetryCount,
    required AsmrDownloadTaskStatus status,
    required int totalFiles,
    required int completedFiles,
    required int skippedFiles,
    required int failedFiles,
    required int totalBytes,
    required int downloadedBytes,
    required DateTime startedAt,
    String? currentItemPath,
    String? coverOutputPath,
    String? message,
    String? error,
    Map<String, int> fileDownloadedBytes = const {},
    Map<String, int> fileTotalBytes = const {},
    Map<String, double> fileProgressFractions = const {},
    Map<String, int> fileRetryAttempts = const {},
    Map<String, String> fileEntityTags = const {},
    Map<String, String> actualOutputPaths = const {},
    Set<String> completedFilePaths = const {},
    Set<String> skippedFilePaths = const {},
    Set<String> failedFilePaths = const {},
    Set<String> manuallyRetryingFilePaths = const {},
    List<AsmrTrackFile> selectedRoots = const [],
  }) => AsmrDownloadTaskSnapshot._(
    instanceId: Object(),
    work: work,
    destinationRoot: destinationRoot,
    workFolderName: workFolderName,
    requestedWorkFolderName: requestedWorkFolderName,
    conflictPolicy: conflictPolicy,
    saveMetadata: saveMetadata,
    saveCover: saveCover,
    automaticFileRetryCount: automaticFileRetryCount,
    status: status,
    totalFiles: totalFiles,
    completedFiles: completedFiles,
    skippedFiles: skippedFiles,
    failedFiles: failedFiles,
    totalBytes: totalBytes,
    downloadedBytes: downloadedBytes,
    startedAt: startedAt,
    currentItemPath: currentItemPath,
    coverOutputPath: coverOutputPath,
    message: message,
    error: error,
    fileDownloadedBytes: fileDownloadedBytes,
    fileTotalBytes: fileTotalBytes,
    fileProgressFractions: fileProgressFractions,
    fileRetryAttempts: fileRetryAttempts,
    fileEntityTags: fileEntityTags,
    actualOutputPaths: actualOutputPaths,
    completedFilePaths: completedFilePaths,
    skippedFilePaths: skippedFilePaths,
    failedFilePaths: failedFilePaths,
    manuallyRetryingFilePaths: manuallyRetryingFilePaths,
    selectedRoots: selectedRoots,
  );

  AsmrDownloadTaskSnapshot._({
    required this.instanceId,
    required this.work,
    required this.destinationRoot,
    required this.workFolderName,
    String? requestedWorkFolderName,
    required this.conflictPolicy,
    this.saveMetadata = true,
    this.saveCover = false,
    this.automaticFileRetryCount = kMaxAsmrDownloadRetryCount,
    required this.status,
    required this.totalFiles,
    required this.completedFiles,
    required this.skippedFiles,
    required this.failedFiles,
    required this.totalBytes,
    required this.downloadedBytes,
    this.bytesPerSecond = 0,
    required this.startedAt,
    this.currentItemPath,
    this.coverOutputPath,
    this.message,
    this.error,
    Map<String, int> fileDownloadedBytes = const {},
    Map<String, int> fileTotalBytes = const {},
    Map<String, double> fileProgressFractions = const {},
    Map<String, int> fileRetryAttempts = const {},
    Map<String, String> fileEntityTags = const {},
    Map<String, String> actualOutputPaths = const {},
    Set<String> completedFilePaths = const {},
    Set<String> skippedFilePaths = const {},
    Set<String> failedFilePaths = const {},
    Set<String> manuallyRetryingFilePaths = const {},
    List<AsmrTrackFile> selectedRoots = const [],
    bool? hasUnknownFileSizes,
  }) : requestedWorkFolderName = requestedWorkFolderName ?? workFolderName,
       fileDownloadedBytes = _freezeFileProgress(fileDownloadedBytes),
       fileTotalBytes = immutableMap(fileTotalBytes),
       fileProgressFractions = immutableMap(fileProgressFractions),
       fileRetryAttempts = immutableMap(fileRetryAttempts),
       fileEntityTags = immutableMap(fileEntityTags),
       actualOutputPaths = immutableMap(actualOutputPaths),
       completedFilePaths = immutableSet(completedFilePaths),
       skippedFilePaths = immutableSet(skippedFilePaths),
       failedFilePaths = immutableSet(failedFilePaths),
       manuallyRetryingFilePaths = immutableSet(manuallyRetryingFilePaths),
       selectedRoots = immutableList(selectedRoots),
       _cachedHasUnknownFileSizes = hasUnknownFileSizes;

  final bool? _cachedHasUnknownFileSizes;

  final AsmrWork work;
  final String destinationRoot;
  final String workFolderName;
  final String requestedWorkFolderName;
  final AsmrDownloadConflictPolicy conflictPolicy;
  final bool saveMetadata;
  final bool saveCover;
  final int automaticFileRetryCount;
  final AsmrDownloadTaskStatus status;
  final int totalFiles;
  final int completedFiles;
  final int skippedFiles;
  final int failedFiles;
  final int totalBytes;
  final int downloadedBytes;
  final int bytesPerSecond;
  Duration? get estimatedRemaining {
    if (bytesPerSecond <= 0) return null;
    final total = estimatedTotalBytes;
    if (total == null || total <= downloadedBytes) return null;
    return Duration(
      seconds: ((total - downloadedBytes) / bytesPerSecond).ceil(),
    );
  }

  // Undo callbacks live only in this process. Progress updates retain identity.
  final Object instanceId;
  final DateTime startedAt;
  final String? currentItemPath;
  final String? coverOutputPath;
  final String? message;
  final String? error;
  final Map<String, int> fileDownloadedBytes;

  Map<String, int> mergeFileProgress(Map<String, int?> updates) {
    final current = fileDownloadedBytes;
    if (current is _FileProgress) return current.withUpdates(updates);
    Map<String, int>? next;
    for (final entry in updates.entries) {
      final value = entry.value;
      if (current[entry.key] == value) continue;
      next ??= Map.of(current);
      if (value == null) {
        next.remove(entry.key);
      } else {
        next[entry.key] = value;
      }
    }
    return next ?? current;
  }

  Map<String, int> increasedFileProgressSince(Map<String, int> previous) {
    final current = fileDownloadedBytes;
    if (identical(current, previous)) return const {};
    if (current is _FileProgress && previous is _FileProgress) {
      return current.increasedSince(previous);
    }
    return {
      for (final entry in current.entries)
        if (entry.value > (previous[entry.key] ?? 0)) entry.key: entry.value,
    };
  }

  final Map<String, int> fileTotalBytes;
  // HLS chapters restart after interruption, so these fractions are not persisted.
  final Map<String, double> fileProgressFractions;
  final Map<String, int> fileRetryAttempts;
  final Map<String, String> fileEntityTags;
  final Map<String, String> actualOutputPaths;
  String get workKey => work.workKey;
  final Set<String> completedFilePaths;
  final Set<String> skippedFilePaths;
  final Set<String> failedFilePaths;
  final Set<String> manuallyRetryingFilePaths;
  final List<AsmrTrackFile> selectedRoots;

  String get workRootPath {
    if (PathMatcher.isContentUri(destinationRoot)) {
      final normalizedRoot = destinationRoot.trim().replaceAll(
        RegExp(r'/+$'),
        '',
      );
      if (normalizedRoot.contains('::')) {
        return '$normalizedRoot/$workFolderName';
      }
      return '$normalizedRoot::$workFolderName';
    }
    return path.join(destinationRoot, workFolderName);
  }

  bool get isActive =>
      status == AsmrDownloadTaskStatus.preparing ||
      status == AsmrDownloadTaskStatus.downloading;

  // A snapshot is immutable; receiving chunks must not rescan every file.
  late final bool hasUnknownFileSizes =
      _cachedHasUnknownFileSizes ??
      fileTotalBytes.values.any((size) => size <= 0);

  // HLS output has no Content-Length. Estimate from written bytes and chapter
  // time without treating that estimate as a durable size or a byte limit.
  int? estimateFileTotalBytes(String relativePath) {
    final fraction = fileProgressFractions[relativePath];
    final bytes = fileDownloadedBytes[relativePath] ?? 0;
    if (fraction == null || !fraction.isFinite || fraction <= 0 || bytes <= 0) {
      return null;
    }
    return (bytes / fraction.clamp(0.0, 1.0)).ceil();
  }

  late final int? estimatedTotalBytes = _computeEstimatedTotalBytes();

  int? _computeEstimatedTotalBytes() {
    if (!hasUnknownFileSizes) return totalBytes;
    var total = totalBytes;
    for (final entry in fileTotalBytes.entries) {
      if (entry.value > 0) continue;
      final estimate = estimateFileTotalBytes(entry.key);
      if (estimate == null) return null;
      total += estimate - entry.value;
    }
    return total;
  }

  double? get progress {
    if (totalFiles > 0 && fileProgressFractions.isNotEmpty) {
      final activeProgress = fileProgressFractions.entries
          .where((entry) => !completedFilePaths.contains(entry.key))
          .fold<double>(0, (sum, entry) => sum + entry.value);
      return ((completedFiles + skippedFiles + activeProgress) / totalFiles)
          .clamp(0.0, 1.0);
    }
    if (totalBytes > 0 && !hasUnknownFileSizes) {
      return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalFiles > 0) {
      return ((completedFiles + skippedFiles) / totalFiles).clamp(0.0, 1.0);
    }
    return null;
  }

  AsmrDownloadTaskSnapshot copyWith({
    bool newInstance = false,
    String? workFolderName,
    AsmrDownloadTaskStatus? status,
    AsmrDownloadConflictPolicy? conflictPolicy,
    int? totalFiles,
    int? completedFiles,
    int? skippedFiles,
    int? failedFiles,
    int? totalBytes,
    int? downloadedBytes,
    int? bytesPerSecond,
    String? currentItemPath,
    String? coverOutputPath,
    String? message,
    String? error,
    Map<String, int>? fileDownloadedBytes,
    Map<String, int>? fileTotalBytes,
    Map<String, double>? fileProgressFractions,
    Map<String, int>? fileRetryAttempts,
    Map<String, String>? fileEntityTags,
    Map<String, String>? actualOutputPaths,
    Set<String>? completedFilePaths,
    Set<String>? skippedFilePaths,
    Set<String>? failedFilePaths,
    Set<String>? manuallyRetryingFilePaths,
    List<AsmrTrackFile>? selectedRoots,
  }) {
    return AsmrDownloadTaskSnapshot._(
      instanceId: newInstance ? Object() : instanceId,
      work: work,
      destinationRoot: destinationRoot,
      workFolderName: workFolderName ?? this.workFolderName,
      requestedWorkFolderName: requestedWorkFolderName,
      conflictPolicy: conflictPolicy ?? this.conflictPolicy,
      saveMetadata: saveMetadata,
      saveCover: saveCover,
      automaticFileRetryCount: automaticFileRetryCount,
      status: status ?? this.status,
      totalFiles: totalFiles ?? this.totalFiles,
      completedFiles: completedFiles ?? this.completedFiles,
      skippedFiles: skippedFiles ?? this.skippedFiles,
      failedFiles: failedFiles ?? this.failedFiles,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      bytesPerSecond:
          (status ?? this.status) == AsmrDownloadTaskStatus.downloading
          ? bytesPerSecond ?? this.bytesPerSecond
          : 0,
      startedAt: startedAt,
      currentItemPath: currentItemPath ?? this.currentItemPath,
      coverOutputPath: coverOutputPath ?? this.coverOutputPath,
      message: message ?? this.message,
      error: error ?? this.error,
      fileDownloadedBytes: fileDownloadedBytes ?? this.fileDownloadedBytes,
      fileTotalBytes: fileTotalBytes ?? this.fileTotalBytes,
      fileProgressFractions:
          fileProgressFractions ?? this.fileProgressFractions,
      fileRetryAttempts: fileRetryAttempts ?? this.fileRetryAttempts,
      fileEntityTags: fileEntityTags ?? this.fileEntityTags,
      actualOutputPaths: actualOutputPaths ?? this.actualOutputPaths,
      completedFilePaths: completedFilePaths ?? this.completedFilePaths,
      skippedFilePaths: skippedFilePaths ?? this.skippedFilePaths,
      failedFilePaths: failedFilePaths ?? this.failedFilePaths,
      manuallyRetryingFilePaths:
          manuallyRetryingFilePaths ?? this.manuallyRetryingFilePaths,
      selectedRoots: selectedRoots ?? this.selectedRoots,
      hasUnknownFileSizes:
          fileTotalBytes == null ||
              identical(fileTotalBytes, this.fileTotalBytes)
          ? hasUnknownFileSizes
          : null,
    );
  }
}

Map<String, int> _freezeFileProgress(Map<String, int> values) {
  if (values is _FileProgress) return values;
  return values.length > _FileProgress._shardCount
      ? _FileProgress(values)
      : immutableMap(values);
}

/// Snapshots of long downloads share the untouched shards between publishes.
final class _FileProgress extends UnmodifiableMapBase<String, int> {
  factory _FileProgress(Map<String, int> values) {
    final shards = List.generate(_shardCount, (_) => <String, int>{});
    values.forEach((key, value) => shards[_shardOf(key)][key] = value);
    return _FileProgress._(shards, values.length);
  }

  _FileProgress._(this._shards, this.length);

  static const _shardCount = 64;
  final List<Map<String, int>> _shards;
  @override
  final int length;

  static int _shardOf(String key) => key.hashCode & (_shardCount - 1);

  @override
  int? operator [](Object? key) =>
      key is String ? _shards[_shardOf(key)][key] : null;

  @override
  Iterable<String> get keys sync* {
    for (final shard in _shards) {
      yield* shard.keys;
    }
  }

  @override
  void forEach(void Function(String, int) action) {
    for (final shard in _shards) {
      shard.forEach(action);
    }
  }

  _FileProgress withUpdates(Map<String, int?> updates) {
    List<Map<String, int>>? next;
    var nextLength = length;
    for (final entry in updates.entries) {
      final index = _shardOf(entry.key);
      final shard = _shards[index];
      final previous = shard[entry.key];
      final value = entry.value;
      if (previous == value) continue;
      next ??= List.of(_shards);
      if (identical(next[index], shard)) next[index] = Map.of(shard);
      if (value == null) {
        next[index].remove(entry.key);
        nextLength--;
      } else {
        next[index][entry.key] = value;
        if (previous == null) nextLength++;
      }
    }
    return next == null ? this : _FileProgress._(next, nextLength);
  }

  Map<String, int> increasedSince(_FileProgress previous) {
    return {
      for (var index = 0; index < _shardCount; index++)
        if (!identical(_shards[index], previous._shards[index]))
          for (final entry in _shards[index].entries)
            if (entry.value > (previous._shards[index][entry.key] ?? 0))
              entry.key: entry.value,
    };
  }
}

class AsmrDownloadButtonViewState {
  const AsmrDownloadButtonViewState({
    required this.visible,
    required this.progress,
  });

  /// Quantizes progress to 0.5% increments (200 steps) so sub-pixel chunk
  /// deltas do not rebuild or repaint the header button at 8 Hz.
  static double? quantizeProgress(double? value) {
    if (value == null || !value.isFinite) return null;
    final clamped = value.clamp(0.0, 1.0);
    return (clamped * 200).round() / 200.0;
  }

  final bool visible;
  final double? progress;

  @override
  bool operator ==(Object other) {
    return other is AsmrDownloadButtonViewState &&
        visible == other.visible &&
        progress == other.progress;
  }

  @override
  int get hashCode => Object.hash(visible, progress);
}

class AsmrDownloadTaskShellViewState {
  const AsmrDownloadTaskShellViewState({
    required this.hasTask,
    required this.isActive,
  });

  final bool hasTask;
  final bool isActive;

  @override
  bool operator ==(Object other) {
    return other is AsmrDownloadTaskShellViewState &&
        hasTask == other.hasTask &&
        isActive == other.isActive;
  }

  @override
  int get hashCode => Object.hash(hasTask, isActive);
}

class AsmrDownloadTaskProgressViewState {
  const AsmrDownloadTaskProgressViewState({
    required this.progress,
    required this.status,
    required this.completedFiles,
    required this.totalFiles,
    required this.skippedFiles,
    required this.failedFiles,
    required this.downloadedBytes,
    required this.totalBytes,
  });

  final double? progress;
  final AsmrDownloadTaskStatus status;
  final int completedFiles;
  final int totalFiles;
  final int skippedFiles;
  final int failedFiles;
  final int downloadedBytes;
  final int totalBytes;

  @override
  bool operator ==(Object other) {
    return other is AsmrDownloadTaskProgressViewState &&
        progress == other.progress &&
        status == other.status &&
        completedFiles == other.completedFiles &&
        totalFiles == other.totalFiles &&
        skippedFiles == other.skippedFiles &&
        failedFiles == other.failedFiles &&
        downloadedBytes == other.downloadedBytes &&
        totalBytes == other.totalBytes;
  }

  @override
  int get hashCode => Object.hash(
    progress,
    status,
    completedFiles,
    totalFiles,
    skippedFiles,
    failedFiles,
    downloadedBytes,
    totalBytes,
  );
}

class AsmrDownloadTaskHeaderViewState {
  const AsmrDownloadTaskHeaderViewState({
    required this.title,
    required this.status,
    required this.currentItemPath,
    required this.error,
    required this.failedFiles,
    required this.completedFiles,
  });

  final String title;
  final AsmrDownloadTaskStatus status;
  final String? currentItemPath;
  final String? error;
  final int failedFiles;
  final int completedFiles;

  @override
  bool operator ==(Object other) {
    return other is AsmrDownloadTaskHeaderViewState &&
        title == other.title &&
        status == other.status &&
        currentItemPath == other.currentItemPath &&
        error == other.error &&
        failedFiles == other.failedFiles &&
        completedFiles == other.completedFiles;
  }

  @override
  int get hashCode => Object.hash(
    title,
    status,
    currentItemPath,
    error,
    failedFiles,
    completedFiles,
  );
}

final class AsmrDownloadButtonProgressTracker {
  int _totalBytes = 0;
  int _downloadedBytes = 0;
  int _unknownSizeTasks = 0;
  int _totalFiles = 0;
  double _progressUnits = 0;

  void update(AsmrDownloadTaskSnapshot? previous, AsmrDownloadTaskSnapshot? next) {
    if (previous != null && previous.isActive) {
      _totalBytes -= previous.totalBytes;
      _downloadedBytes -= previous.downloadedBytes;
      if (previous.hasUnknownFileSizes) _unknownSizeTasks--;
      _totalFiles -= previous.totalFiles;
      _progressUnits -= (previous.progress ?? 0) * previous.totalFiles;
    }
    if (next != null && next.isActive) {
      _totalBytes += next.totalBytes;
      _downloadedBytes += next.downloadedBytes;
      if (next.hasUnknownFileSizes) _unknownSizeTasks++;
      _totalFiles += next.totalFiles;
      _progressUnits += (next.progress ?? 0) * next.totalFiles;
    }
  }

  AsmrDownloadButtonViewState viewState({required bool visible}) {
    if (!visible) {
      return const AsmrDownloadButtonViewState(visible: false, progress: null);
    }
    final double? progress = _unknownSizeTasks > 0
        ? (_totalFiles > 0 ? (_progressUnits / _totalFiles).clamp(0.0, 1.0) : null)
        : (_totalBytes > 0 ? (_downloadedBytes / _totalBytes).clamp(0.0, 1.0) : null);
    return AsmrDownloadButtonViewState(
      visible: true,
      progress: AsmrDownloadButtonViewState.quantizeProgress(progress),
    );
  }
}

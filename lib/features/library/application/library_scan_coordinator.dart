import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/media/path_matcher.dart';
import 'library_catalog.dart';
import 'library_scanner_service.dart';

enum LibraryScanOperation { refresh, importFolder, importLibrary, importFiles }

enum LibraryScanPhase { idle, running, success, cancelled, failure }

@immutable
class LibraryScanState {
  const LibraryScanState({
    this.phase = LibraryScanPhase.idle,
    this.operation,
    this.outcome,
    this.failure,
  });

  final LibraryScanPhase phase;
  final LibraryScanOperation? operation;
  final LibraryScanOutcome? outcome;
  final AppFailure? failure;
}

class LibraryScanCoordinator extends ChangeNotifier {
  LibraryScanCoordinator({LibraryScannerService? scanner})
    : _scanner = scanner ?? LibraryScannerService();

  final LibraryScannerService _scanner;
  LibraryScanState _state = const LibraryScanState();
  int _operationGeneration = 0;
  bool _disposed = false;

  LibraryScanState get state => _state;

  Future<LibraryScanOutcome?> refresh({
    required LibraryCatalog catalog,
    required LibraryScanLabels labels,
    bool importAudioDetails = true,
    bool refreshWorkFiles = true,
    void Function(int generation)? onScanStarted,
  }) => _run(
    catalog: catalog,
    operation: LibraryScanOperation.refresh,
    task: (generation) => _withBackupImport(
      catalog,
      () => _scanner.refreshWatchedFolders(
        provider: catalog,
        labels: labels,
        onScanStarted: onScanStarted,
      ),
      generation: generation,
      enabled: importAudioDetails,
      skipWhenUnchanged: true,
      onlyMissing: true,
      refreshWorkFiles: refreshWorkFiles && importAudioDetails,
    ),
  );

  Future<LibraryScanOutcome?> importFolder({
    required LibraryCatalog catalog,
    required LibraryScanLabels labels,
  }) => _run(
    catalog: catalog,
    operation: LibraryScanOperation.importFolder,
    task: (generation) => _withBackupImport(
      catalog,
      () => _scanner.addFolder(provider: catalog, labels: labels),
      generation: generation,
    ),
  );

  Future<LibraryScanOutcome?> importFolderPath(
    String folderPath, {
    required LibraryCatalog catalog,
    required LibraryScanLabels labels,
  }) => _run(
    catalog: catalog,
    operation: LibraryScanOperation.importFolder,
    task: (generation) => _withBackupImport(
      catalog,
      () => _scanner.addFolderAtPath(
        folderPath,
        provider: catalog,
        labels: labels,
      ),
      generation: generation,
    ),
  );

  Future<LibraryScanOutcome?> registerImportedArchive({
    required LibraryCatalog catalog,
    required LibraryScanLabels labels,
    required String destinationRoot,
    required String workFolderPath,
    required String workFolderName,
    String? detectedRjCode,
  }) async {
    final prefillSource =
        detectedRjCode != null && detectedRjCode.trim().isNotEmpty
        ? '${detectedRjCode.trim()} $workFolderName'
        : workFolderName;
    if (detectedRjCode != null && detectedRjCode.trim().isNotEmpty) {
      await catalog.prefillAudioDetailRjCodeFromText(
        workFolderPath,
        prefillSource,
      );
    }
    final insideManagedRoot =
        catalog.watchedLibraries.any(
          (root) => PathMatcher.isWithinOrEqual(destinationRoot, root),
        ) ||
        catalog.watchedFolders.any(
          (root) => PathMatcher.isWithinOrEqual(destinationRoot, root),
        );
    if (insideManagedRoot) {
      return refresh(catalog: catalog, labels: labels);
    }
    return importFolderPath(
      workFolderPath,
      catalog: catalog,
      labels: labels,
    );
  }

  Future<LibraryScanOutcome?> importLibrary({
    required LibraryCatalog catalog,
    required LibraryScanLabels labels,
  }) => _run(
    catalog: catalog,
    operation: LibraryScanOperation.importLibrary,
    task: (generation) => _withBackupImport(
      catalog,
      () => _scanner.addLibrary(provider: catalog, labels: labels),
      generation: generation,
    ),
  );

  Future<LibraryScanOutcome?> importFiles({
    required LibraryCatalog catalog,
    required LibraryScanLabels labels,
  }) => _run(
    catalog: catalog,
    operation: LibraryScanOperation.importFiles,
    task: (generation) => _withBackupImport(
      catalog,
      () => _scanner.addFiles(provider: catalog, labels: labels),
      generation: generation,
    ),
  );

  Future<LibraryScanOutcome?> _withBackupImport(
    LibraryCatalog catalog,
    Future<LibraryScanOutcome?> Function() scan, {
    required int generation,
    bool enabled = true,
    bool skipWhenUnchanged = false,
    bool onlyMissing = false,
    bool refreshWorkFiles = false,
  }) async {
    final outcome = await scan();
    if (!_isCurrent(generation)) return null;
    if (outcome == null || (!enabled && _preparationFor(catalog) == null)) {
      return outcome;
    }
    final partialRefresh =
        outcome.code == LibraryScanOutcomeCode.failed &&
        outcome.source == 'refresh' &&
        outcome.addedCount > 0;
    if (!_canImportBackups(outcome.code) && !partialRefresh) {
      return outcome;
    }
    if (skipWhenUnchanged &&
        outcome.code == LibraryScanOutcomeCode.refreshNoChanges) {
      await _prepareCatalog(
        catalog,
        generation,
        refreshFiles: refreshWorkFiles,
      );
      return outcome;
    }
    final import = !enabled
        ? null
        : await catalog.importAudioDetailBackups(onlyMissing: onlyMissing);
    if (!_isCurrent(generation)) return null;
    await _prepareCatalog(catalog, generation, refreshFiles: refreshWorkFiles);
    if (import == null ||
        (import.failureCount == 0 && import.importedCount == 0)) {
      return outcome;
    }
    return LibraryScanOutcome(
      code: outcome.code,
      source: outcome.source,
      details: <String, Object?>{
        ...outcome.details,
        'detailImportCount': import.importedCount,
        'detailImportFailureCount': import.failureCount,
      },
    );
  }

  Future<void> _prepareCatalog(
    LibraryCatalog catalog,
    int generation, {
    required bool refreshFiles,
  }) async {
    final preparation = _preparationFor(catalog);
    if (preparation != null) {
      await preparation.prepareLibraryWorks(
        refreshFiles: refreshFiles,
        isActive: () => _isCurrent(generation),
      );
    } else {
      unawaited(_backfillDurations(catalog));
    }
  }

  LibraryCatalogPreparation? _preparationFor(LibraryCatalog catalog) {
    if (catalog is! LibraryCatalogPreparation) return null;
    final preparation = catalog as LibraryCatalogPreparation;
    return preparation.preparesLibraryWorks ? preparation : null;
  }

  Future<void> _backfillDurations(LibraryCatalog catalog) async {
    try {
      await catalog.backfillMissingLibraryDurations();
    } catch (error, stackTrace) {
      AppLogService.warning(
        'library_scan_duration_backfill_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  bool _canImportBackups(LibraryScanOutcomeCode code) {
    return code != LibraryScanOutcomeCode.permissionDenied &&
        code != LibraryScanOutcomeCode.alreadyRunning &&
        code != LibraryScanOutcomeCode.cancelled &&
        code != LibraryScanOutcomeCode.failed;
  }

  void cancel(LibraryCatalogWriter catalog) {
    if (_disposed) return;
    _operationGeneration++;
    catalog.cancelScan();
    _setState(
      LibraryScanState(
        phase: LibraryScanPhase.cancelled,
        operation: _state.operation,
      ),
    );
  }

  Future<LibraryScanOutcome?> _run({
    required LibraryCatalog catalog,
    required LibraryScanOperation operation,
    required Future<LibraryScanOutcome?> Function(int generation) task,
  }) async {
    if (_disposed) return null;
    if (_state.phase == LibraryScanPhase.running) {
      return LibraryScanOutcome(
        code: LibraryScanOutcomeCode.alreadyRunning,
        source: _sourceFor(operation),
      );
    }
    final generation = ++_operationGeneration;
    _setState(
      LibraryScanState(phase: LibraryScanPhase.running, operation: operation),
    );
    try {
      await catalog.scanIdle;
      if (!_isCurrent(generation)) return null;
      final outcome = await task(generation);
      if (!_isCurrent(generation)) return null;
      if (outcome == null) {
        _setState(const LibraryScanState());
        return null;
      }
      final phase = _phaseFor(outcome.code);
      final failure = phase == LibraryScanPhase.failure
          ? AppFailure(
              kind: AppFailureKind.scan,
              code: outcome.code.name,
              message: 'Library scan did not complete.',
              details: <String, Object?>{
                'source': outcome.source,
                ...outcome.details,
              },
            )
          : null;
      _setState(
        LibraryScanState(
          phase: phase,
          operation: operation,
          outcome: outcome,
          failure: failure,
        ),
      );
      AppCacheService.scheduleEnforce();
      return outcome;
    } catch (error, stackTrace) {
      if (!_isCurrent(generation)) return null;
      AppLogService.error(
        'library_scan_operation_failed operation=${operation.name}',
        error: error,
        stackTrace: stackTrace,
      );
      final failure = AppFailure(
        kind: AppFailureKind.scan,
        code: 'scan_failed',
        message: 'Library scan failed.',
        cause: error,
        details: <String, Object?>{'operation': operation.name},
      );
      _setState(
        LibraryScanState(
          phase: LibraryScanPhase.failure,
          operation: operation,
          failure: failure,
        ),
      );
      throw failure;
    }
  }

  bool _isCurrent(int generation) {
    return !_disposed && generation == _operationGeneration;
  }

  String _sourceFor(LibraryScanOperation operation) => switch (operation) {
    LibraryScanOperation.refresh => 'refresh',
    LibraryScanOperation.importFolder => 'import_folder',
    LibraryScanOperation.importLibrary => 'import_library',
    LibraryScanOperation.importFiles => 'import_files',
  };

  LibraryScanPhase _phaseFor(LibraryScanOutcomeCode code) {
    if (code == LibraryScanOutcomeCode.cancelled) {
      return LibraryScanPhase.cancelled;
    }
    if (code == LibraryScanOutcomeCode.permissionDenied ||
        code == LibraryScanOutcomeCode.failed ||
        code == LibraryScanOutcomeCode.alreadyRunning) {
      return LibraryScanPhase.failure;
    }
    return LibraryScanPhase.success;
  }

  void _setState(LibraryScanState value) {
    if (_disposed) return;
    _state = value;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _operationGeneration++;
    super.dispose();
  }
}

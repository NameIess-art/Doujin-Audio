import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/core/errors/app_failure.dart';
import 'package:doujin_audio/features/library/application/library_catalog.dart';
import 'package:doujin_audio/features/library/application/library_scan_coordinator.dart';
import 'package:doujin_audio/features/library/application/library_scanner_service.dart';
import 'package:doujin_audio/features/library/application/audio_detail_repository.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/features/library/presentation/library_scan_feedback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const labels = LibraryScanLabels(
    chooseMusicFolder: 'music',
    chooseLibraryFolder: 'library',
    chooseAudioFiles: 'files',
    importedFiles: 'imported',
    manuallySelectedFiles: 'selected',
  );

  test(
    'manual refresh discovers attachment changes without new audio',
    () async {
      final catalog = _AttachmentRefreshCatalog();
      final coordinator = LibraryScanCoordinator(
        scanner: _FakeScanner(
          (_, _) async => LibraryScanOutcome(
            code: LibraryScanOutcomeCode.refreshNoChanges,
            source: 'refresh',
          ),
        ),
      );
      addTearDown(coordinator.dispose);
      catalog.onDiskAttachments.add('new-booklet.pdf');

      final result = await coordinator.refresh(
        catalog: catalog,
        labels: labels,
      );

      expect(result?.code, LibraryScanOutcomeCode.refreshNoChanges);
      expect(catalog.prepareCalls, 1);
      expect(catalog.indexedAttachments, contains('new-booklet.pdf'));
    },
  );

  test('refresh stores and returns the typed scan outcome', () async {
    LibraryScanLabels? receivedLabels;
    final scanner = _FakeScanner((_, actualLabels) async {
      receivedLabels = actualLabels;
      return LibraryScanOutcome(
        code: LibraryScanOutcomeCode.refreshAdded,
        source: 'refresh',
        details: <String, Object?>{'count': 2},
      );
    });
    final coordinator = LibraryScanCoordinator(scanner: scanner);
    final catalog = _FakeCatalog();
    addTearDown(coordinator.dispose);

    final outcome = await coordinator.refresh(catalog: catalog, labels: labels);

    expect(receivedLabels, same(labels));
    expect(outcome?.code, LibraryScanOutcomeCode.refreshAdded);
    expect(outcome?.addedCount, 2);
    expect(catalog.detailImportCount, 1);
    expect(catalog.lastImportOnlyMissing, isTrue);
    expect(catalog.durationBackfillCount, 1);
    expect(coordinator.state.phase, LibraryScanPhase.success);
    expect(coordinator.state.outcome, same(outcome));
    expect(coordinator.state.failure, isNull);
  });

  test('refresh forwards the acquired scan generation to its owner', () async {
    int? acquiredGeneration;
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner(
        (_, _) async => LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshNoChanges,
          source: 'refresh',
        ),
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.refresh(
      catalog: _FakeCatalog(),
      labels: labels,
      onScanStarted: (generation) => acquiredGeneration = generation,
    );

    expect(acquiredGeneration, 1);
  });

  test(
    'failure outcome is typed and does not contain localized UI text',
    () async {
      final coordinator = LibraryScanCoordinator(
        scanner: _FakeScanner(
          (_, _) async => LibraryScanOutcome(
            code: LibraryScanOutcomeCode.permissionDenied,
            source: 'refresh',
          ),
        ),
      );
      addTearDown(coordinator.dispose);

      final outcome = await coordinator.refresh(
        catalog: _FakeCatalog(),
        labels: labels,
      );

      expect(outcome?.code, LibraryScanOutcomeCode.permissionDenied);
      expect(coordinator.state.phase, LibraryScanPhase.failure);
      expect(coordinator.state.failure?.code, 'permissionDenied');
      expect(
        coordinator.state.failure?.message,
        'Library scan did not complete.',
      );
    },
  );

  test('failed refresh reaches failure state and feedback', () async {
    final catalog = _FakeCatalog();
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner(
        (_, _) async => LibraryScanOutcome(
          code: LibraryScanOutcomeCode.failed,
          source: 'refresh',
          details: <String, Object?>{'count': 1, 'failureCount': 1},
        ),
      ),
    );
    addTearDown(coordinator.dispose);
    SharedPreferences.setMockInitialValues({});
    final i18n = AppLanguageProvider();
    addTearDown(i18n.dispose);
    await i18n.initialized;

    final outcome = await coordinator.refresh(catalog: catalog, labels: labels);

    expect(coordinator.state.phase, LibraryScanPhase.failure);
    expect(coordinator.state.failure?.details, containsPair('failureCount', 1));
    expect(catalog.detailImportCount, 1);
    expect(
      LibraryScanPresentationMapper.feedback(outcome!, i18n)?.tone,
      AppFeedbackTone.destructive,
    );
  });

  test('startup refresh can skip JSON detail import', () async {
    final catalog = _FakeCatalog();
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner(
        (_, _) async => LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshNoChanges,
          source: 'refresh',
        ),
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.refresh(
      catalog: catalog,
      labels: labels,
      importAudioDetails: false,
    );

    expect(catalog.detailImportCount, 0);
    expect(catalog.durationBackfillCount, 0);
  });

  test('unchanged manual refresh skips JSON detail import', () async {
    final catalog = _FakeCatalog();
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner(
        (_, _) async => LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshNoChanges,
          source: 'refresh',
        ),
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.refresh(catalog: catalog, labels: labels);

    expect(catalog.detailImportCount, 0);
    expect(catalog.durationBackfillCount, 1);
  });

  test('manual refresh reports explicit detail import failures', () async {
    final catalog = _FakeCatalog(
      importResult: const AudioDetailBackupImportResult(failureCount: 2),
    );
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner(
        (_, _) async => LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshAdded,
          source: 'refresh',
        ),
      ),
    );
    addTearDown(coordinator.dispose);

    final outcome = await coordinator.refresh(catalog: catalog, labels: labels);

    expect(catalog.detailImportCount, 1);
    expect(outcome?.details['detailImportFailureCount'], 2);
  });

  test(
    'duration backfill starts after JSON import without delaying scan',
    () async {
      final pendingImport = Completer<AudioDetailBackupImportResult>();
      final pendingDuration = Completer<void>();
      final catalog = _FakeCatalog(
        pendingImport: pendingImport.future,
        pendingDuration: pendingDuration.future,
      );
      final coordinator = LibraryScanCoordinator(
        scanner: _FakeScanner(
          (_, _) async => LibraryScanOutcome(
            code: LibraryScanOutcomeCode.refreshAdded,
            source: 'refresh',
          ),
        ),
      );
      addTearDown(coordinator.dispose);
      final scan = coordinator.refresh(catalog: catalog, labels: labels);
      await pumpEventQueue();
      expect(catalog.durationBackfillCount, 0);
      pendingImport.complete(const AudioDetailBackupImportResult());
      await scan;
      expect(catalog.durationBackfillCount, 1);
      expect(pendingDuration.isCompleted, isFalse);
      pendingDuration.complete();
    },
  );

  test('cancel during JSON import prevents duration backfill', () async {
    final pendingImport = Completer<AudioDetailBackupImportResult>();
    final catalog = _FakeCatalog(pendingImport: pendingImport.future);
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner(
        (_, _) async => LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshAdded,
          source: 'refresh',
        ),
      ),
    );
    addTearDown(coordinator.dispose);
    final scan = coordinator.refresh(catalog: catalog, labels: labels);
    await pumpEventQueue();
    coordinator.cancel(catalog);
    pendingImport.complete(const AudioDetailBackupImportResult());
    expect(await scan, isNull);
    expect(catalog.durationBackfillCount, 0);
  });

  test(
    'technical exception is retained as cause behind a stable failure',
    () async {
      final cause = StateError('private scanner detail');
      final coordinator = LibraryScanCoordinator(
        scanner: _FakeScanner(
          (_, _) => Future<LibraryScanOutcome>.error(cause),
        ),
      );
      addTearDown(coordinator.dispose);

      await expectLater(
        coordinator.refresh(catalog: _FakeCatalog(), labels: labels),
        throwsA(
          isA<AppFailure>()
              .having((failure) => failure.code, 'code', 'scan_failed')
              .having(
                (failure) => failure.message,
                'message',
                'Library scan failed.',
              )
              .having((failure) => failure.cause, 'cause', same(cause)),
        ),
      );
      expect(coordinator.state.phase, LibraryScanPhase.failure);
      expect(coordinator.state.failure?.cause, same(cause));
    },
  );

  test('a cancelled scan cannot publish its late success', () async {
    final pending = Completer<LibraryScanOutcome>();
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner((_, _) => pending.future),
    );
    final catalog = _FakeCatalog();
    addTearDown(coordinator.dispose);

    final scan = coordinator.refresh(catalog: catalog, labels: labels);
    coordinator.cancel(catalog);
    pending.complete(
      LibraryScanOutcome(
        code: LibraryScanOutcomeCode.refreshAdded,
        source: 'late',
      ),
    );

    final outcome = await scan;
    expect(outcome, isNull);
    expect(catalog.detailImportCount, 0);
    expect(coordinator.state.phase, LibraryScanPhase.cancelled);
  });

  test('a disposed coordinator ignores a late scan completion', () async {
    final pending = Completer<LibraryScanOutcome>();
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner((_, _) => pending.future),
    );

    final scan = coordinator.refresh(catalog: _FakeCatalog(), labels: labels);
    coordinator.dispose();
    pending.complete(
      LibraryScanOutcome(
        code: LibraryScanOutcomeCode.refreshAdded,
        source: 'late',
      ),
    );

    await expectLater(scan, completion(isNull));
  });

  test('scan success waits for the prepared catalog to be ready', () async {
    final preparation = Completer<void>();
    final catalog = _PreparingCatalog(preparation.future);
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner(
        (_, _) async => LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshAdded,
          source: 'refresh',
        ),
      ),
    );
    addTearDown(coordinator.dispose);
    final result = coordinator.refresh(catalog: catalog, labels: labels);
    await pumpEventQueue();
    expect(catalog.prepareCalls, 1);
    expect(coordinator.state.phase, LibraryScanPhase.running);
    preparation.complete();
    expect((await result)?.code, LibraryScanOutcomeCode.refreshAdded);
    expect(coordinator.state.phase, LibraryScanPhase.success);
  });

  test('new scan after cancel waits for catalog scanIdle rollback', () async {
    final rollback = Completer<void>();
    final catalog = _FakeCatalog(pendingScanIdle: rollback.future);
    var refreshCalls = 0;
    final coordinator = LibraryScanCoordinator(
      scanner: _FakeScanner((_, _) async {
        refreshCalls++;
        return LibraryScanOutcome(
          code: LibraryScanOutcomeCode.refreshNoChanges,
          source: 'refresh',
        );
      }),
    );
    addTearDown(coordinator.dispose);

    coordinator.cancel(catalog);
    final nextScan = coordinator.refresh(catalog: catalog, labels: labels);
    await pumpEventQueue();
    expect(refreshCalls, 0);
    expect(coordinator.state.phase, LibraryScanPhase.running);

    rollback.complete();
    final outcome = await nextScan;
    expect(refreshCalls, 1);
    expect(outcome?.code, LibraryScanOutcomeCode.refreshNoChanges);
    expect(coordinator.state.phase, LibraryScanPhase.success);
  });
}

typedef _RefreshHandler =
    Future<LibraryScanOutcome> Function(
      LibraryCatalog catalog,
      LibraryScanLabels labels,
    );

class _PreparingCatalog extends _FakeCatalog
    implements LibraryCatalogPreparation {
  _PreparingCatalog(this.preparation);

  final Future<void> preparation;
  int prepareCalls = 0;

  @override
  bool get preparesLibraryWorks => true;

  @override
  Future<void> prepareLibraryWorks({
    bool refreshFiles = false,
    bool Function()? isActive,
  }) {
    prepareCalls++;
    expect(isActive?.call(), isTrue);
    return preparation;
  }
}

class _FakeScanner extends LibraryScannerService {
  _FakeScanner(this._refresh);

  final _RefreshHandler _refresh;

  @override
  Future<LibraryScanOutcome> refreshWatchedFolders({
    required LibraryCatalog provider,
    required LibraryScanLabels labels,
    void Function(int generation)? onScanStarted,
  }) {
    onScanStarted?.call(1);
    return _refresh(provider, labels);
  }
}

class _FakeCatalog implements LibraryCatalog {
  _FakeCatalog({
    this.importResult = const AudioDetailBackupImportResult(),
    this.pendingImport,
    this.pendingDuration,
    this.pendingScanIdle,
  });

  final AudioDetailBackupImportResult importResult;
  final Future<AudioDetailBackupImportResult>? pendingImport;
  final Future<void>? pendingDuration;
  final Future<void>? pendingScanIdle;
  int detailImportCount = 0;
  int durationBackfillCount = 0;
  bool? lastImportOnlyMissing;

  @override
  Future<void> get scanIdle => pendingScanIdle ?? Future<void>.value();

  @override
  void cancelScan() {}

  @override
  Future<AudioDetailBackupImportResult> importAudioDetailBackups({
    bool onlyMissing = false,
  }) async {
    detailImportCount++;
    lastImportOnlyMissing = onlyMissing;
    return pendingImport ?? importResult;
  }

  @override
  Future<void> backfillMissingLibraryDurations({
    Future<Duration?> Function(String path)? durationReader,
  }) async {
    durationBackfillCount++;
    await pendingDuration;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AttachmentRefreshCatalog extends _PreparingCatalog {
  _AttachmentRefreshCatalog() : super(Future<void>.value());

  final onDiskAttachments = <String>{};
  final indexedAttachments = <String>{};

  @override
  Future<void> prepareLibraryWorks({
    bool refreshFiles = false,
    bool Function()? isActive,
  }) async {
    await super.prepareLibraryWorks(
      refreshFiles: refreshFiles,
      isActive: isActive,
    );
    if (refreshFiles) indexedAttachments.addAll(onDiskAttachments);
  }
}

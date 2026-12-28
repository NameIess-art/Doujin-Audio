import 'dart:async';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/dlsite_metadata.dart';
import 'package:doujin_audio/features/library/application/dlsite_metadata_batch_session.dart';
import 'package:doujin_audio/features/library/application/dlsite_metadata_service.dart';
import 'package:doujin_audio/features/library/domain/audio_library_category.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  AudioLibraryCategoryEntry entry(String id) {
    final target = AudioDetailTarget.libraryRootFolder('/library/$id');
    return AudioLibraryCategoryEntry(
      target: target,
      title: id,
      path: target.targetPath,
      isFolder: true,
      detail: AudioDetail.empty(target).copyWith(rjCode: 'RJ000$id'),
      tracks: const [],
    );
  }

  DlsiteMetadata metadata(String id) => DlsiteMetadata(
    rjCode: 'RJ000$id',
    workTitle: 'Work $id',
    circleName: 'Circle',
    voiceActors: const [],
    tags: const [],
  );

  test('maps lookup outcomes to found, not found, and failed states', () async {
    final searching = Completer<List<DlsiteMetadata>>();
    final session = DlsiteMetadataBatchSession(
      entries: [entry('001'), entry('002'), entry('003'), entry('004')],
      lookup: (query) => switch (query.rjCode) {
        'RJ000001' => Future<List<DlsiteMetadata>>.value([metadata('001')]),
        'RJ000002' => Future<List<DlsiteMetadata>>.error(
          const DlsiteMetadataException(
            'not found',
            kind: DlsiteMetadataFailureKind.notFound,
          ),
        ),
        'RJ000003' => Future<List<DlsiteMetadata>>.error(StateError('offline')),
        _ => searching.future,
      },
    );
    addTearDown(session.dispose);

    session.start();
    await Future<void>.delayed(Duration.zero);

    expect(session.items[0].status, DlsiteMetadataBatchLookupStatus.found);
    expect(session.items[1].status, DlsiteMetadataBatchLookupStatus.notFound);
    expect(session.items[2].status, DlsiteMetadataBatchLookupStatus.failed);
    expect(session.items[3].status, DlsiteMetadataBatchLookupStatus.searching);
    expect(session.hasPendingLookups, isTrue);
    final failed = session.filteredIndices(DlsiteMetadataBatchFilter.failed);
    expect(failed, [1, 2]);
    expect(session.filteredIndices(DlsiteMetadataBatchFilter.review), [0]);

    searching.complete([metadata('004')]);
    await Future<void>.delayed(Duration.zero);
    expect(session.items[3].status, DlsiteMetadataBatchLookupStatus.found);
    expect(session.hasPendingLookups, isFalse);
    expect(
      session.filteredIndices(DlsiteMetadataBatchFilter.failed),
      same(failed),
    );
    expect(session.filteredIndices(DlsiteMetadataBatchFilter.review), [0, 3]);
  });

  test('keeps at most three lookups active and retries failures', () async {
    final pending = <String, Completer<List<DlsiteMetadata>>>{};
    final calls = <String, int>{};
    final session = DlsiteMetadataBatchSession(
      entries: [entry('001'), entry('002'), entry('003'), entry('004')],
      lookup: (query) {
        final id = query.rjCode!;
        calls[id] = (calls[id] ?? 0) + 1;
        return (pending[id] ??= Completer<List<DlsiteMetadata>>()).future;
      },
    );
    addTearDown(session.dispose);

    session.start();
    await Future<void>.delayed(Duration.zero);
    expect(calls.keys, unorderedEquals(['RJ000001', 'RJ000002', 'RJ000003']));

    pending['RJ000001']!.complete([metadata('001')]);
    await Future<void>.delayed(Duration.zero);
    expect(calls.keys, contains('RJ000004'));

    pending['RJ000002']!.completeError(StateError('offline'));
    await Future<void>.delayed(Duration.zero);
    expect(session.items[1].status, DlsiteMetadataBatchLookupStatus.failed);

    pending.remove('RJ000002');
    session.retry(1);
    await Future<void>.delayed(Duration.zero);
    expect(calls['RJ000002'], 2);
  });

  test('retains confirmed metadata and saves only confirmed works', () async {
    final saved = <DlsiteMetadataBatchItem>[];
    final session = DlsiteMetadataBatchSession(
      entries: [entry('001'), entry('002')],
      lookup: (query) async => [metadata(query.rjCode!.substring(5))],
      apply: (item) async {
        saved.add(item);
      },
    );
    addTearDown(session.dispose);

    session.start();
    await Future<void>.delayed(Duration.zero);
    final confirmed = metadata('001').copyWith(workTitle: 'Edited work');
    session.confirm(0, metadata: confirmed, saveCover: true);

    expect(session.items[0].status, DlsiteMetadataBatchLookupStatus.confirmed);
    expect(session.items[0].reviewCandidates.first.workTitle, 'Edited work');
    expect(session.confirmedCount, 1);

    final result = await session.applyConfirmed();
    expect(result.savedCount, 1);
    expect(result.skippedCount, 1);
    expect(result.failedCount, 0);
    expect(saved.single.entry.title, '001');
    expect(saved.single.confirmedMetadata?.workTitle, 'Edited work');
  });

  test(
    'summarizes saved, skipped, and failed batch metadata results',
    () async {
      var completedCount = 0;
      final applied = <String>[];
      final session = DlsiteMetadataBatchSession(
        entries: [entry('001'), entry('002'), entry('003'), entry('004')],
        maxConcurrentLookups: 4,
        lookup: (query) => switch (query.rjCode) {
          'RJ000003' => Future<List<DlsiteMetadata>>.error(
            StateError('offline'),
          ),
          _ => Future<List<DlsiteMetadata>>.value([
            metadata(query.rjCode!.substring(5)),
          ]),
        },
        apply: (item) {
          if (item.entry.title == '004') {
            return Future<void>.error(StateError('storage unavailable'));
          }
          applied.add(item.entry.title);
          return Future<void>.value();
        },
        onApplyCompleted: () {
          completedCount++;
          expect(applied, ['001']);
        },
      );
      addTearDown(session.dispose);

      session.start();
      await Future<void>.delayed(Duration.zero);
      session.confirm(0, metadata: metadata('001'), saveCover: false);
      session.confirm(3, metadata: metadata('004'), saveCover: false);

      final result = await session.applyConfirmed();

      expect(result.savedCount, 1);
      expect(result.skippedCount, 1);
      expect(result.failedCount, 2);
      expect(completedCount, 1);
      expect(
        result.savedCount + result.skippedCount + result.failedCount,
        session.items.length,
      );
    },
  );

  test('toggleExcluded excludes and restores item, updating lookups and counts', () async {
    final pending = Completer<List<DlsiteMetadata>>();
    final session = DlsiteMetadataBatchSession(
      entries: [entry('001'), entry('002')],
      lookup: (query) => switch (query.rjCode) {
        'RJ000001' => Future<List<DlsiteMetadata>>.value([metadata('001')]),
        _ => pending.future,
      },
    );
    addTearDown(session.dispose);

    session.start();
    await Future<void>.delayed(Duration.zero);

    expect(session.items[0].status, DlsiteMetadataBatchLookupStatus.found);
    expect(session.items[1].status, DlsiteMetadataBatchLookupStatus.searching);
    expect(session.hasPendingLookups, isTrue);

    // Exclude item 1 (still searching)
    var notified = false;
    session.addListener(() => notified = true);
    session.toggleExcluded(1);

    expect(session.items[1].isExcluded, isTrue);
    expect(notified, isTrue);
    // Since item 1 is excluded, hasPendingLookups should be false
    expect(session.hasPendingLookups, isFalse);

    // Confirm item 0 then exclude it
    session.confirm(0, metadata: metadata('001'), saveCover: false);
    expect(session.confirmedCount, 1);
    session.toggleExcluded(0);
    expect(session.items[0].isExcluded, isTrue);
    expect(session.items[0].isReviewable, isFalse);
    expect(session.confirmedCount, 0);

    // Restore item 0
    session.toggleExcluded(0);
    expect(session.items[0].isExcluded, isFalse);
    expect(session.items[0].isReviewable, isTrue);
    expect(session.confirmedCount, 1);
  });

  test(
    'tracks applied vs saveFailed states and only retries unapplied/failed items',
    () async {
      var failSecond = true;
      final appliedTitles = <String>[];
      final session = DlsiteMetadataBatchSession(
        entries: [entry('001'), entry('002'), entry('003')],
        lookup: (query) => switch (query.rjCode) {
          'RJ000003' => Future<List<DlsiteMetadata>>.error(
            StateError('offline'),
          ),
          _ => Future<List<DlsiteMetadata>>.value([
            metadata(query.rjCode!.substring(5)),
          ]),
        },
        apply: (item) async {
          appliedTitles.add(item.entry.title);
          if (item.entry.title == '002' && failSecond) {
            throw StateError('disk full');
          }
        },
      );
      addTearDown(session.dispose);

      session.start();
      await Future<void>.delayed(Duration.zero);
      expect(session.confirmAllMatched(), 2);
      expect(session.confirmedCount, 2);

      final firstResult = await session.applyConfirmed();
      expect(firstResult.savedCount, 1);
      expect(firstResult.saveFailedCount, 1);
      expect(firstResult.failedCount, 2);
      expect(session.items[0].status, DlsiteMetadataBatchLookupStatus.applied);
      expect(
        session.items[1].status,
        DlsiteMetadataBatchLookupStatus.saveFailed,
      );
      expect(session.items[2].status, DlsiteMetadataBatchLookupStatus.failed);
      expect(session.confirmedCount, 1);

      failSecond = false;
      appliedTitles.clear();
      final retryResult = await session.applyConfirmed();
      expect(appliedTitles, ['002']);
      expect(retryResult.savedCount, 1);
      expect(retryResult.saveFailedCount, 0);
      expect(retryResult.failedCount, 1);
      expect(session.items[1].status, DlsiteMetadataBatchLookupStatus.applied);
      expect(session.confirmedCount, 0);
      expect(session.hasUnappliedWork, isFalse);
    },
  );

  test(
    'nextUnconfirmedFoundIndexFrom skips already-confirmed items and wraps',
    () async {
      final session = DlsiteMetadataBatchSession(
        entries: [entry('001'), entry('002'), entry('003')],
        lookup: (query) async => [metadata(query.rjCode!.substring(5))],
      );
      addTearDown(session.dispose);

      session.start();
      await Future<void>.delayed(Duration.zero);
      session.confirm(1, metadata: metadata('002'), saveCover: false);

      expect(session.nextUnconfirmedFoundIndexFrom(0), 2);
      expect(session.nextUnconfirmedFoundIndexFrom(2), 0);
      expect(session.nextUnconfirmedFoundIndexFrom(2, skippedIndices: {0}), isNull);
      expect(session.nextUnconfirmedFoundIndexFrom(0, skippedIndices: {2}), isNull);
      expect(session.reviewableIndexFrom(2, -1), 1);
      session.confirm(2, metadata: metadata('003'), saveCover: false);
      expect(session.nextUnconfirmedFoundIndexFrom(0), isNull);
    },
  );

  test('applyConfirmed skips excluded items and does not save them', () async {
    final saved = <DlsiteMetadataBatchItem>[];
    final session = DlsiteMetadataBatchSession(
      entries: [entry('001'), entry('002')],
      lookup: (query) async => [metadata(query.rjCode!.substring(5))],
      apply: (item) async {
        saved.add(item);
      },
    );
    addTearDown(session.dispose);

    session.start();
    await Future<void>.delayed(Duration.zero);
    session.confirm(0, metadata: metadata('001'), saveCover: false);
    session.confirm(1, metadata: metadata('002'), saveCover: false);
    expect(session.confirmedCount, 2);

    // Exclude item 1
    session.toggleExcluded(1);
    expect(session.confirmedCount, 1);

    final result = await session.applyConfirmed();
    expect(result.savedCount, 1);
    expect(result.skippedCount, 1);
    expect(saved.length, 1);
    expect(saved.single.entry.title, '001');
  });

  test('applyConfirmed stops applying remaining items after dispose', () async {
    final firstApply = Completer<void>();
    final applied = <String>[];
    final session = DlsiteMetadataBatchSession(
      entries: [entry('001'), entry('002')],
      lookup: (query) async => [metadata(query.rjCode!.substring(5))],
      apply: (item) async {
        applied.add(item.entry.title);
        if (item.entry.title == '001') {
          await firstApply.future;
        }
      },
    );

    session.start();
    await Future<void>.delayed(Duration.zero);
    session.confirm(0, metadata: metadata('001'), saveCover: false);
    session.confirm(1, metadata: metadata('002'), saveCover: false);

    final pendingApply = session.applyConfirmed();
    await Future<void>.delayed(Duration.zero);
    expect(applied, ['001']);

    session.dispose();
    firstApply.complete();
    await pendingApply;

    expect(applied, ['001']);
  });
}

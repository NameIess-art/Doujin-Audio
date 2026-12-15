import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/library/application/audio_detail_cache_service.dart';
import 'package:doujin_audio/features/library/application/audio_detail_repository.dart';
import 'package:doujin_audio/features/library/application/library_work_index_coordinator.dart';
import 'package:doujin_audio/features/library/domain/library_node.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/features/library/domain/library_work_index_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'first preparation batches metadata and publishes only committed headers',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.addAll([FolderNode('a', '/a'), FolderNode('b', '/b')]);
      var committed = false;
      fixture.store.beforeCommit = () async {
        expect(fixture.coordinator.headers, isEmpty);
        committed = true;
      };
      await fixture.coordinator.restore();
      await fixture.coordinator.refresh();
      expect(committed, isTrue);
      expect(fixture.prepareCalls, 2);
      expect(fixture.details.batchCalls, 1);
      expect(fixture.store.singleLoads, 0);
      expect(fixture.coordinator.headers, hasLength(2));
      expect(
        fixture.coordinator.headers.every((record) => record.entries.isEmpty),
        isTrue,
      );
      expect(
        fixture.store.records.values.every(
          (record) => record.entries.isNotEmpty,
        ),
        isTrue,
      );
    },
  );

  test(
    'metadata-only change reuses prepared files and updates the header detail',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.add(FolderNode('a', '/a'));
      await fixture.coordinator.restore();
      await fixture.coordinator.refresh();
      final nodeRevision = fixture.coordinator.nodeRevision;
      final voiceActorRevision = fixture.coordinator.orderingRevision(
        LibrarySortCriterion.voiceActor,
      );
      final titleRevision = fixture.coordinator.orderingRevision(
        LibrarySortCriterion.name,
      );
      fixture.changedScopes.clear();
      fixture.details.values['/a'] = AudioDetail.empty(
        _target('/a'),
      ).copyWith(workTitle: 'Edited');
      fixture.changed('/a');
      await fixture.coordinator.refresh();
      expect(fixture.prepareCalls, 1);
      expect(fixture.sourceLoads, 1);
      expect(fixture.store.singleLoads, 0);
      expect(fixture.coordinator.nodeRevision, nodeRevision);
      expect(
        fixture.coordinator.orderingRevision(LibrarySortCriterion.voiceActor),
        voiceActorRevision,
      );
      expect(
        fixture.coordinator.orderingRevision(LibrarySortCriterion.name),
        titleRevision + 1,
      );
      expect(fixture.changedScopes, [
        [AudioLibraryDetailKey.forTarget(_target('/a'))],
      ]);
      expect(
        fixture.coordinator.resolved(_target('/a'))!.detail!.workTitle,
        'Edited',
      );
    },
  );

  test(
    'cancelling changed work preserves the committed generation and retries its dirty key',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.add(FolderNode('a', '/a'));
      await fixture.coordinator.restore();
      await fixture.coordinator.refresh();
      fixture.details.values['/a'] = AudioDetail.empty(
        _target('/a'),
      ).copyWith(cardCoverPath: '/new.jpg');
      fixture.changed('/a');
      final entered = Completer<void>();
      final release = Completer<void>();
      fixture.beforePrepare = () async {
        entered.complete();
        await release.future;
      };
      var active = true;
      final cancelled = fixture.coordinator.refresh(isActive: () => active);
      final expectation = expectLater(
        cancelled,
        throwsA(isA<AudioDetailOperationCancelled>()),
      );
      await entered.future;
      active = false;
      release.complete();
      await expectation;
      expect(fixture.store.records['/a']!.generation, 1);
      expect(fixture.coordinator.resolved(_target('/a'))!.generation, 1);
      fixture.beforePrepare = null;
      await fixture.coordinator.refresh();
      expect(fixture.store.records['/a']!.generation, 2);
    },
  );

  test(
    'failed new catalog work remains retryable without another catalog change',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.add(FolderNode('a', '/a'));
      await fixture.coordinator.restore();
      fixture.beforePrepare = () async => throw StateError('decode failed');
      await expectLater(fixture.coordinator.refresh(), throwsStateError);
      expect(fixture.coordinator.headers, isEmpty);
      fixture.beforePrepare = null;
      await fixture.coordinator.refresh();
      expect(fixture.coordinator.headers.single.target, _target('/a'));
    },
  );

  test(
    'failed index transaction preserves old headers and retries metadata work',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.add(FolderNode('a', '/a'));
      await fixture.coordinator.restore();
      await fixture.coordinator.refresh();
      fixture.details.values['/a'] = AudioDetail.empty(
        _target('/a'),
      ).copyWith(cardCoverPath: '/new.jpg');
      fixture.changed('/a');
      fixture.store.beforeCommit = () async =>
          throw StateError('database full');
      await expectLater(fixture.coordinator.refresh(), throwsStateError);
      expect(fixture.coordinator.resolved(_target('/a'))!.generation, 1);
      expect(fixture.store.records['/a']!.generation, 1);
      fixture.store.beforeCommit = null;
      await fixture.coordinator.refresh();
      expect(fixture.store.records['/a']!.generation, 2);
    },
  );

  test(
    'catalog mutation while preparing cannot publish a stale directory',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.add(FolderNode('a', '/a'));
      await fixture.coordinator.restore();
      fixture.beforePrepare = () async => fixture.catalogRevision++;
      await expectLater(
        fixture.coordinator.refresh(),
        throwsA(isA<AudioDetailOperationCancelled>()),
      );
      expect(fixture.store.records, isEmpty);
      expect(fixture.coordinator.headers, isEmpty);
      fixture.beforePrepare = null;
      await fixture.coordinator.refresh();
      expect(fixture.store.records, hasLength(1));
    },
  );

  test(
    'explicit file refresh bulk-loads previous directories rather than one read per work',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.addAll([
        for (var i = 0; i < 12; i++) FolderNode('$i', '/$i'),
      ]);
      await fixture.coordinator.restore();
      await fixture.coordinator.refresh();
      fixture.store.singleLoads = 0;
      fixture.store.allLoads = 0;
      await fixture.coordinator.refresh(refreshFiles: true);
      expect(fixture.store.singleLoads, 0);
      expect(fixture.store.allLoads, lessThanOrEqualTo(1));
      expect(fixture.prepareCalls, 24);
    },
  );

  test(
    'renaming one work preserves other records without a bulk directory read',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.addAll([
        for (var i = 0; i < 18; i++) FolderNode('$i', '/$i'),
      ]);
      await fixture.coordinator.restore();
      await fixture.coordinator.refresh();
      final untouched = fixture.store.records['/1'];
      final previous = fixture.catalogRevision++;
      fixture.cards[0] = FolderNode('Renamed', '/renamed');
      fixture.store.allLoads = 0;
      fixture.prepareCalls = 0;

      await fixture.coordinator.refresh(
        refreshTarget: _target('/renamed'),
        previousCatalogRevision: previous,
      );

      expect(fixture.prepareCalls, 1);
      expect(fixture.store.allLoads, 0);
      expect(fixture.store.records['/0'], isNull);
      expect(fixture.coordinator.resolved(_target('/renamed')), isNotNull);
      expect(fixture.store.records['/1'], same(untouched));
    },
  );

  test(
    'saving a cover changes only its indexed header and keeps the directory',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      final first = fixture.record('/a', 1);
      final other = fixture.record('/b', 2);
      fixture.store.records.addAll({'/a': first, '/b': other});
      await fixture.coordinator.restore();
      final contentRevision = fixture.coordinator.contentRevision;
      final nodeRevision = fixture.coordinator.nodeRevision;
      fixture.changedScopes.clear();

      await fixture.coordinator.refreshSavedCover(
        first.target,
        resolvedCover: () => '/new.jpg',
        buildThumbnail: (source) async {
          expect(source, '/new.jpg');
          return null;
        },
      );

      final header = fixture.coordinator.resolved(first.target)!;
      expect(header.coverPath, '/new.jpg');
      expect(header.thumbnailPath, isNull);
      expect(header.generation, first.generation);
      expect(fixture.store.records['/a']!.entries, first.entries);
      expect(fixture.store.records['/b'], same(other));
      expect(fixture.prepareCalls, 0);
      expect(fixture.coordinator.contentRevision, contentRevision);
      expect(fixture.coordinator.nodeRevision, nodeRevision);
      expect(fixture.changedScopes, [
        [AudioLibraryDetailKey.forTarget(first.target)],
      ]);
      expect(fixture.store.singleLoads, 0);
      expect(fixture.store.allLoads, 0);
    },
  );

  test('playback time updates its record and only playback ordering', () async {
    final fixture = _Fixture();
    addTearDown(fixture.dispose);
    final first = fixture.record('/a', 1);
    fixture.store.records['/a'] = first;
    await fixture.coordinator.restore();
    final nodes = fixture.coordinator.nodeRevision;
    final content = fixture.coordinator.contentRevision;
    final now = DateTime(2026, 12, 10);
    fixture.changedScopes.clear();

    fixture.coordinator.updatePlaybackTime(
      first.target,
      MusicTrack(
        path: '/a/1.wav',
        displayName: 'Track',
        groupKey: '/a',
        groupTitle: 'Work',
        groupSubtitle: '',
        isSingle: false,
        lastPlayedAt: now,
      ),
    );

    expect(
      fixture.coordinator.headers.single.lastPlayedAtMs,
      now.millisecondsSinceEpoch,
    );
    expect(fixture.coordinator.nodeRevision, nodes);
    expect(fixture.coordinator.contentRevision, content);
    expect(
      fixture.coordinator.orderingRevision(LibrarySortCriterion.playbackTime),
      1,
    );
    expect(fixture.changedScopes, [
      [AudioLibraryDetailKey.forTarget(first.target)],
    ]);
  });

  test(
    'startup detects missing attachment thumbnail even when cover is intact',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.cards.add(FolderNode('a', '/a'));
      fixture.store.records['/a'] = fixture
          .record('/a', 1)
          .copyWith(
            entries: const [
              LibraryWorkEntry(
                sourcePath: '/a/image.png',
                relativePath: 'image.png',
                parentPath: '',
                name: 'image.png',
                kind: LibraryWorkEntryKind.image,
                thumbnailPath: '/missing.jpg',
              ),
            ],
          );
      await IOOverrides.runZoned(() async {
        await fixture.coordinator.restore();
        await fixture.coordinator.refresh();
        expect(fixture.prepareCalls, 1);
        expect(fixture.store.records['/a']!.generation, 2);
      }, createFile: (path) => _FakeFile(path));
    },
  );
}

final class _Fixture {
  final store = _Store();
  final details = _Details();
  final cards = <LibraryNode>[];
  int catalogRevision = 1;
  int sourceLoads = 0;
  int prepareCalls = 0;
  final changedScopes = <List<String>?>[];
  Future<void> Function()? beforePrepare;
  late final coordinator = LibraryWorkIndexCoordinator(
    store: store,
    details: details,
    loadCards: () async {
      sourceLoads++;
      return cards;
    },
    waitForWrites: () async {},
    catalogRevision: () => catalogRevision,
    progress: (_, _, _) {},
    inputFingerprint: (_, detail) => detail.cardCoverPath ?? 'original',
    onRecordsChanged: (keys) => changedScopes.add(keys?.toList()),
    prepare: (work, detail, previous, refreshFiles, isCurrent) async {
      prepareCalls++;
      await beforePrepare?.call();
      if (!isCurrent()) throw const AudioDetailOperationCancelled();
      return record(work.path, (previous?.generation ?? 0) + 1).copyWith(
        detail: detail,
        sourceFingerprint: detail.cardCoverPath ?? 'original',
      );
    },
  );

  LibraryWorkRecord record(String path, int generation) => LibraryWorkRecord(
    target: _target(path),
    sourceRoot: path,
    title: path,
    trackCount: 1,
    durationMs: 1000,
    hasSubtitle: false,
    sourceFingerprint: 'original',
    generation: generation,
    thumbnailPath: '/cover.jpg',
    entries: [
      LibraryWorkEntry(
        sourcePath: '$path/1.wav',
        relativePath: '1.wav',
        parentPath: '',
        name: '1.wav',
        kind: LibraryWorkEntryKind.audio,
      ),
    ],
  );

  void changed(String path) => coordinator.detailChanged(
    AudioDetailCacheChange(
      revision: 1,
      targetKeys: {AudioLibraryDetailKey.forTarget(_target(path))},
    ),
  );

  Future<void> dispose() async {
    await coordinator.dispose();
    await details.dispose();
  }
}

AudioDetailTarget _target(String path) =>
    AudioDetailTarget.libraryRootFolder(path);

final class _Details extends AudioDetailCacheService {
  _Details() : super(repository: _UnusedRepository());
  final values = <String, AudioDetail>{};
  int batchCalls = 0;

  @override
  Future<List<AudioDetailLoadResult>> loadMany(
    Iterable<AudioDetailTarget> targets, {
    bool Function()? isActive,
  }) async {
    batchCalls++;
    return [
      for (final target in targets)
        AudioDetailLoadResult(
          detail: values[target.targetPath] ?? AudioDetail.empty(target),
        ),
    ];
  }
}

final class _UnusedRepository implements AudioDetailRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Store implements LibraryWorkIndexStore {
  final records = <String, LibraryWorkRecord>{};
  Future<void> Function()? beforeCommit;
  int singleLoads = 0;
  int allLoads = 0;

  @override
  Future<bool> updateWorkCover(
    AudioDetailTarget target, {
    required String coverPath,
    required String? thumbnailPath,
  }) async {
    final work = records[target.targetPath];
    if (work == null) return false;
    records[target.targetPath] = work.copyWith(
      artwork: (coverPath: coverPath, thumbnailPath: thumbnailPath),
    );
    return true;
  }

  @override
  Future<void> replaceWorkIndex(
    Iterable<LibraryWorkRecord> works, {
    Iterable<AudioDetailTarget> removedTargets = const [],
    void Function()? checkCurrent,
  }) async {
    await beforeCommit?.call();
    checkCurrent?.call();
    for (final target in removedTargets) {
      records.remove(target.targetPath);
    }
    for (final work in works) {
      records[work.target.targetPath] = work;
    }
  }

  @override
  Future<LibraryWorkRecord?> loadWorkIndex(
    AudioDetailTarget target, {
    bool includeEntries = true,
  }) async {
    singleLoads++;
    final work = records[target.targetPath];
    return includeEntries ? work : work?.copyWith(entries: const []);
  }

  @override
  Future<List<LibraryWorkRecord>> loadWorkIndexes({
    bool forSearch = false,
  }) async {
    allLoads++;
    return records.values.toList();
  }

  @override
  Future<List<LibraryWorkRecord>> loadWorkIndexesForTargets(
    Iterable<AudioDetailTarget> targets,
  ) async {
    allLoads++;
    return [for (final target in targets) ?records[target.targetPath]];
  }

  @override
  Future<List<LibraryWorkRecord>> loadWorkCards({
    int offset = 0,
    int? limit,
  }) async => records.values
      .skip(offset)
      .take(limit ?? records.length)
      .map((work) => work.copyWith(entries: const []))
      .toList();

  @override
  Future<List<LibraryWorkRecord>> loadWorkCardsForTargets(
    Iterable<AudioDetailTarget> targets,
  ) async => [
    for (final target in targets)
      if (records[target.targetPath] case final work?)
        work.copyWith(entries: const []),
  ];

  @override
  Future<Set<AudioDetailTarget>?> searchWorkTargets({
    required List<String> requiredTerms,
    required List<String> optionalTerms,
  }) async => null;

  @override
  Future<List<LibraryWorkEntry>> loadWorkDirectory(
    AudioDetailTarget target, {
    String parentPath = '',
  }) async =>
      records[target.targetPath]?.entries
          .where((entry) => entry.parentPath == parentPath)
          .toList() ??
      [];

  @override
  Future<int> countWorkCards() async => records.length;
  @override
  Future<List<LibraryWorkRecord>> loadWorkPreparationStates() =>
      loadWorkCards();
  @override
  Future<void> clearWorkIndex() async => records.clear();

  @override
  Future<Map<AudioDetailTarget, List<String>>> loadWorkArtifactPaths() async =>
      {
        for (final work in records.values)
          work.target: [
            if (work.coverPath != null) work.coverPath!,
            if (work.thumbnailPath != null) work.thumbnailPath!,
            for (final entry in work.entries)
              if (entry.thumbnailPath != null) entry.thumbnailPath!,
          ],
      };
}

final class _FakeFile implements File {
  _FakeFile(this.path);
  @override
  final String path;
  @override
  Future<bool> exists() async => path != '/missing.jpg';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

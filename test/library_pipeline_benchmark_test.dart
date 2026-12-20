import 'dart:convert';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_prepared_projection.dart';
import 'package:doujin_audio/features/library/application/library_scan_models.dart';
import 'package:doujin_audio/features/library/application/library_scanner_isolate.dart';
import 'package:doujin_audio/features/library/domain/audio_library_category.dart';
import 'package:doujin_audio/features/library/domain/library_entry.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/features/library/presentation/library_view_models.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_library_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_helpers.dart' show createTempTestDir;

const _enabled = bool.fromEnvironment('LIBRARY_OFFLINE_BENCHMARK');
const _fileBacked = bool.fromEnvironment('LIBRARY_BENCHMARK_WAL');
const _root = 'C:/Music Library';
const _samples = 5;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'catalog startup and derived snapshots at 10k and 50k tracks',
    () async {
      SharedPreferences.setMockInitialValues({});
      for (final trackCount in [10000, 50000]) {
        final tracks = _makeTracks(trackCount);
        final workPaths = tracks
            .map((track) => track.groupKey)
            .toSet()
            .toList();
        final AppDatabase appDatabase;
        if (_fileBacked) {
          final directory = await createTempTestDir('library_benchmark_');
          AppDatabase.setDatabasesPathForTest(directory.path);
          addTearDown(() => AppDatabase.setDatabasesPathForTest(null));
          appDatabase = AppDatabase.forTest();
        } else {
          appDatabase = AppDatabase.test(SqliteDatabase.inMemory());
        }
        try {
          final db = await appDatabase.databaseForTest;
          if (_fileBacked) {
            expect(db.hasWalReadPool, isTrue);
          } else {
            await AppDatabase.createSchemaForTest(db);
          }
          final repository = SqliteLibraryRepository(database: appDatabase);
          await appDatabase.upsertTracks(tracks);
          await repository.commitLibraryBatch(
            tracks: [],
            entries: [
              for (final track in tracks)
                LibraryEntry.track(
                  libraryPath: _root,
                  track: track,
                  parentPath: track.groupKey,
                  state: LibraryEntryState.active,
                ),
            ],
            catalogSettings: {
              'group_order_v1': jsonEncode(workPaths),
              'watched_folders_v1': '[]',
              'watched_libraries_v1': jsonEncode([_root]),
            },
          );
          final detailTargets = workPaths
              .map(AudioDetailTarget.libraryRootFolder)
              .toList();
          await repository.upsertMany([
            for (final target in detailTargets)
              AudioDetail.empty(
                target,
              ).copyWith(voiceActors: ['Voice 2', 'Voice 1'], tags: ['Z', 'A']),
          ]);

          final startupUs = <int>[];
          final derivedUs = <int>[];
          final detailsUs = <int>[];
          final treeUs = <int>[];
          final firstSearchUs = <int>[];
          final repeatSearchUs = <int>[];
          final workerColdUs = <int>[];
          final workerRepeatUs = <int>[];
          final trackReadUs = <int>[];
          final entryReadUs = <int>[];
          final category = AudioLibraryCategorySnapshot(
            entries: const [],
            structureRevision: 1,
            detailRevision: 0,
          );
          for (var sample = 0; sample <= _samples; sample++) {
            final facade = LibraryFacade.create(databaseRepository: repository);
            try {
              final startup = Stopwatch()..start();
              await facade.loadPersistedState();
              startup.stop();
              expect(facade.library, hasLength(trackCount));
              expect(facade.libraryCards, hasLength(workPaths.length));
              expect(facade.state.isInitialized, isTrue);

              final build = Stopwatch()..start();
              final derived = await facade.snapshotCacheService
                  .buildDerivedSnapshot();
              build.stop();
              expect(derived.libraryByPath, hasLength(trackCount));
              expect(derived.cardSnapshot.tree, hasLength(workPaths.length));

              final detailRead = Stopwatch()..start();
              final details = await repository.loadMany(detailTargets);
              detailRead.stop();
              expect(details, hasLength(detailTargets.length));
              expect(details.last.voiceActors, ['Voice 2', 'Voice 1']);
              final treeBuild = Stopwatch()..start();
              final tree = await facade.loadLibraryTree();
              if (sample > 0) treeUs.add(treeBuild.elapsedMicroseconds);
              final index = LibrarySearchIndex();
              final firstSearch = Stopwatch()..start();
              final firstResult = index.resolve(
                tree: tree,
                query: 'Track 0',
                structureRevision: 1,
              );
              firstSearch.stop();
              expect(firstResult.matchCount, workPaths.length);
              final repeatedSearch = Stopwatch()..start();
              for (var trackIndex = 1; trackIndex <= 4; trackIndex++) {
                final result = index.resolve(
                  tree: tree,
                  query: 'Track $trackIndex',
                  structureRevision: 1,
                );
                expect(result.matchCount, workPaths.length);
              }
              repeatedSearch.stop();
              index.dispose();
              final background = LibrarySearchIndex();
              final workerClock = Stopwatch()..start();
              try {
                for (var i = 0; i <= 4; i++) {
                  final result = await background.searchInBackground(
                    tree: tree,
                    query: 'Track $i',
                    structureRevision: 1,
                    detailRevision: 0,
                    categorySnapshot: category,
                  );
                  expect(result.matchCount, workPaths.length);
                  if (i == 0) {
                    if (sample > 0) {
                      workerColdUs.add(workerClock.elapsedMicroseconds);
                    }
                    workerClock.reset();
                  }
                }
                if (sample > 0) {
                  workerRepeatUs.add(workerClock.elapsedMicroseconds);
                }
              } finally {
                background.dispose();
              }
              final read = Stopwatch()..start();
              final loadedTracks = await repository.loadStartupTracks();
              if (sample > 0) trackReadUs.add(read.elapsedMicroseconds);
              expect(loadedTracks, hasLength(trackCount));
              read.reset();
              final entries = (await repository.loadAllLibraryEntries())
                  .toList();
              if (sample > 0) entryReadUs.add(read.elapsedMicroseconds);
              expect(entries, hasLength(trackCount));
              if (sample > 0) {
                startupUs.add(startup.elapsedMicroseconds);
                derivedUs.add(build.elapsedMicroseconds);
                detailsUs.add(detailRead.elapsedMicroseconds);
                firstSearchUs.add(firstSearch.elapsedMicroseconds);
                repeatSearchUs.add(repeatedSearch.elapsedMicroseconds);
              }
            } finally {
              await facade.dispose();
            }
          }
          _report('persisted_library_ready', trackCount, startupUs);
          _report('derived_snapshot_worker', trackCount, derivedUs);
          _report('sqlite_audio_details_read', detailTargets.length, detailsUs);
          _report('full_tree_build', trackCount, treeUs);
          _report('first_search', trackCount, firstSearchUs);
          _report('four_new_searches', trackCount, repeatSearchUs);
          _report('worker_first_search', trackCount, workerColdUs);
          _report('worker_four_new_searches', trackCount, workerRepeatUs);
          _report('startup_tracks_read', trackCount, trackReadUs);
          _report('startup_entries_read', trackCount, entryReadUs);
          final byWork = <String, List<MusicTrack>>{};
          for (final track in tracks) {
            byWork.putIfAbsent(track.groupKey, () => []).add(track);
          }
          final write = Stopwatch()..start();
          Future<void> writeIndex() => repository.replaceWorkIndex(
            byWork.entries.map(
              (work) => LibraryWorkRecord(
                target: AudioDetailTarget.libraryRootFolder(work.key),
                sourceRoot: _root,
                title: work.value.first.groupTitle,
                trackCount: work.value.length,
                durationMs: 0,
                hasSubtitle: false,
                sourceFingerprint: 'benchmark',
                entries: [
                  for (final (index, track) in work.value.indexed)
                    LibraryWorkEntry(
                      sourcePath: track.path,
                      relativePath: track.displayName,
                      parentPath: '',
                      name: track.displayName,
                      kind: LibraryWorkEntryKind.audio,
                      sortOrder: index,
                    ),
                ],
              ),
            ),
          );
          await writeIndex();
          _report('prepared_index_write', trackCount, [
            write.elapsedMicroseconds,
          ]);
          final rewrites = <int>[];
          for (var sample = 0; sample < _samples; sample++) {
            write.reset();
            await writeIndex();
            rewrites.add(write.elapsedMicroseconds);
            expect(await repository.countWorkCards(), workPaths.length);
          }
          _report('prepared_index_rewrite', trackCount, rewrites);
          final firstPages = <int>[];
          final distantPages = <int>[];
          final directories = <int>[];
          final headers = <int>[];
          final indexedSearch = <int>[];
          for (var sample = 0; sample < _samples; sample++) {
            final clock = Stopwatch()..start();
            final first = await repository.loadWorkCardsForTargets(
              detailTargets.take(40),
            );
            firstPages.add(clock.elapsedMicroseconds);
            expect(first, hasLength(40));
            clock.reset();
            final distant = await repository.loadWorkCardsForTargets(
              detailTargets.skip(detailTargets.length - 40),
            );
            distantPages.add(clock.elapsedMicroseconds);
            expect(distant, hasLength(40));
            clock.reset();
            final directory = await repository.loadWorkDirectory(
              distant.last.target,
            );
            directories.add(clock.elapsedMicroseconds);
            expect(directory, hasLength(10));
            clock.reset();
            final allHeaders = await repository.loadWorkCards();
            headers.add(clock.elapsedMicroseconds);
            expect(allHeaders, hasLength(detailTargets.length));
            clock.reset();
            final tree = await prepareIndexedLibraryTree(
              await repository.loadWorkIndexes(forSearch: true),
            );
            final index = LibrarySearchIndex();
            expect(
              index
                  .resolve(tree: tree, query: 'Track 0', structureRevision: 1)
                  .matchCount,
              workPaths.length,
            );
            indexedSearch.add(clock.elapsedMicroseconds);
            index.dispose();
          }
          _report('prepared_first_page', trackCount, firstPages);
          _report('prepared_distant_page', trackCount, distantPages);
          _report('prepared_one_directory', trackCount, directories);
          _report('prepared_startup_headers', trackCount, headers);
          _report('prepared_search_cold', trackCount, indexedSearch);
        } finally {
          await appDatabase.close();
        }
      }
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'scan merge isolates at 10k and 50k tracks',
    () async {
      const chunkSize = 120;
      for (final trackCount in [10000, 50000]) {
        final tracks = _makeTracks(trackCount);
        final chunks = [
          for (var offset = 0; offset < trackCount; offset += chunkSize)
            ScanMergeIsolatePayload(
              scannedTracks: [
                for (final track in tracks.skip(offset).take(chunkSize))
                  ScannedTrack(
                    path: track.path,
                    displayName: track.displayName,
                    groupKey: track.groupKey,
                    groupTitle: track.groupTitle,
                    groupSubtitle: track.groupSubtitle,
                    isSingle: track.isSingle,
                    isVideo: track.isVideo,
                    scannedAt: track.scannedAt,
                  ),
              ],
              library: [],
              libraryRoot: _root,
              promoteRootTracksToSingles: false,
              i18nImportedFiles: 'Imported',
              i18nManuallySelectedFiles: 'Selected',
              exclusionMatcher: null,
            ),
        ];
        final repeatedSpawnUs = <int>[];
        final reusedWorkerUs = <int>[];
        for (var sample = 0; sample <= _samples; sample++) {
          for (final reuse in sample.isEven ? [false, true] : [true, false]) {
            final worker = reuse ? LibraryScanMergeWorker() : null;
            final timer = Stopwatch()..start();
            var added = 0;
            try {
              for (final chunk in chunks) {
                final result = worker == null
                    ? await compute(processScannedTracksInIsolate, chunk)
                    : await worker.merge(chunk);
                added += result.trackBatch.length;
                expect(
                  result.trackBatch.last.path,
                  chunk.scannedTracks.last.path,
                );
              }
            } finally {
              await worker?.dispose();
              timer.stop();
            }
            expect(added, trackCount);
            if (sample > 0) {
              (reuse ? reusedWorkerUs : repeatedSpawnUs).add(
                timer.elapsedMicroseconds,
              );
            }
          }
        }
        _report('scan_compute_per_chunk', trackCount, repeatedSpawnUs);
        _report('scan_reused_merge_worker', trackCount, reusedWorkerUs);
      }
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

List<MusicTrack> _makeTracks(int trackCount) =>
    List.generate(trackCount, (index) {
      final workName = 'Work ${index ~/ 10}';
      final work = '$_root/$workName';
      return MusicTrack(
        path: '$work/Disc 1/Track ${index % 10}.mp3',
        displayName: 'Track ${index % 10}',
        groupKey: work,
        groupTitle: workName,
        groupSubtitle: work,
        isSingle: false,
        scannedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      );
    });

void _report(String operation, int count, List<int> samplesUs) {
  final sorted = [...samplesUs]..sort();
  debugPrint(
    'LIBRARY_PERF ${jsonEncode({'operation': operation, 'database': _fileBacked ? 'wal' : 'memory', 'count': count, 'samplesUs': samplesUs, 'medianUs': sorted[sorted.length ~/ 2], 'p95Us': sorted[(sorted.length * 0.95).ceil() - 1]})}',
  );
}

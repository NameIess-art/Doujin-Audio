import 'package:doujin_audio/app/application/my_works.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/persistence/persistence_records.dart';
import 'package:doujin_audio/features/player/data/sqlite_listening_activity_details_repository.dart';
import 'package:doujin_audio/features/player/domain/listening_activity.dart';
import 'package:doujin_audio/features/player/domain/listening_insights.dart';
import 'package:flutter_test/flutter_test.dart';

MusicTrack _track(String key, String title) => MusicTrack(
  path: '/music/$key/01.mp3',
  displayName: '01.mp3',
  groupKey: '/music/$key',
  groupTitle: title,
  groupSubtitle: key,
  isSingle: false,
);

void main() {
  group('buildListeningInsightsReport', () {
    final now = DateTime(2026, 6, 15, 20); // Monday

    test('computes totals, streaks, weekdays, and rankings accurately', () {
      final allDays = [
        // 3-day historical streak in May
        ListeningDay(
          date: DateTime(2026, 5),
          duration: const Duration(minutes: 20),
        ),
        ListeningDay(
          date: DateTime(2026, 5, 2),
          duration: const Duration(minutes: 25),
        ),
        ListeningDay(
          date: DateTime(2026, 5, 3),
          duration: const Duration(minutes: 30),
        ),
        // Active 2-day current streak ending yesterday (Sat + Sun)
        ListeningDay(
          date: DateTime(2026, 6, 13), // Saturday
          duration: const Duration(minutes: 40),
        ),
        ListeningDay(
          date: DateTime(2026, 6, 14), // Sunday
          duration: const Duration(minutes: 60),
        ),
      ];

      final workA = ListeningHistoryEntry(
        workKey: 'rj:RJ100001',
        track: _track('RJ100001', 'Work Alpha'),
      );
      final workB = ListeningHistoryEntry(
        workKey: 'rj:RJ100002',
        track: _track('RJ100002', 'Work Beta'),
      );

      final report = buildListeningInsightsReport(
        range: ListeningReportRange.days7,
        allDays: allDays,
        rangeWorks: [
          (entry: workA, duration: const Duration(minutes: 70)),
          (entry: workB, duration: const Duration(minutes: 30)),
        ],
        resolveWorkMeta: (entry) => entry.workKey == workA.workKey
            ? (
                voiceActors: const ['CV Alice', 'cv alice', 'CV Bob'],
                circleName: 'Circle Star',
                tags: const ['Whisper', 'Rain'],
                completed: true,
              )
            : (
                voiceActors: const ['CV Bob'],
                circleName: 'Circle Moon',
                tags: const ['Rain'],
                completed: false,
              ),
        now: now,
      );

      expect(report.totalDuration, const Duration(minutes: 100));
      expect(report.activeDays, 2);
      expect(report.dailyAverage, const Duration(minutes: 50));
      // Ended yesterday -> still counts as current streak!
      expect(report.currentStreakDays, 2);
      // Longest streak is computed globally so it is always >= currentStreakDays.
      expect(report.longestStreakDays, 3);
      expect(report.totalWorksHeard, 2);
      expect(report.completedWorksCount, 1);
      expect(report.completionRate, 0.5);
      // Saturday = index 5, Sunday = index 6
      expect(report.weekdayTotals[5], const Duration(minutes: 40));
      expect(report.weekdayTotals[6], const Duration(minutes: 60));
      expect(report.weekdayTotals[0], Duration.zero);

      // CV Bob appears in both works (70 + 30 = 100m), CV Alice in workA (70m)
      expect(report.topVoiceActors.map((e) => e.label), ['CV Bob', 'CV Alice']);
      expect(report.topVoiceActors.first.duration, const Duration(minutes: 100));
      expect(report.topVoiceActors.first.workCount, 2);
      expect(report.topVoiceActors[1].workCount, 1);

      expect(report.topCircles.map((e) => e.label), [
        'Circle Star',
        'Circle Moon',
      ]);
      expect(report.topTags.map((e) => e.label), ['Rain', 'Whisper']);
      expect(report.topTags.first.duration, const Duration(minutes: 100));
      expect(report.topWorks.map((e) => e.entry.workKey), [
        'rj:RJ100001',
        'rj:RJ100002',
      ]);
    });

    test('allTime computes longest streak across entire history', () {
      final report = buildListeningInsightsReport(
        range: ListeningReportRange.allTime,
        allDays: [
          ListeningDay(
            date: DateTime(2026),
            duration: const Duration(minutes: 10),
          ),
          ListeningDay(
            date: DateTime(2026, 1, 2),
            duration: const Duration(minutes: 10),
          ),
          ListeningDay(
            date: DateTime(2026, 1, 3),
            duration: const Duration(minutes: 10),
          ),
          ListeningDay(
            date: DateTime(2026, 1, 4),
            duration: const Duration(minutes: 10),
          ),
          ListeningDay(
            date: DateTime(2026, 6, 10),
            duration: const Duration(minutes: 15),
          ),
        ],
        rangeWorks: const [],
        resolveWorkMeta: (_) => (
          voiceActors: const [],
          circleName: '',
          tags: const [],
          completed: false,
        ),
        now: now,
      );

      expect(report.longestStreakDays, 4);
      expect(report.currentStreakDays, 0);
      expect(report.activeDays, 5);
      expect(report.completionRate, isNull);
    });

    test('resolveListeningWorkMeta merges MyWork and track remoteMetadata', () {
      final track = MusicTrack(
        path: 'asmr://123/01.mp3',
        displayName: '01.mp3',
        groupKey: 'asmr://123',
        groupTitle: 'Online Title',
        groupSubtitle: 'RJ999001',
        isSingle: false,
        tags: const ['Ear'],
        remoteMetadataKind: 'asmr.one',
        remoteMetadata: const {
          'rjCode': 'RJ999001',
          'voiceActors': ['CV Hana'],
          'circleName': 'Night Circle',
          'tags': ['Whisper'],
          'listenStatus': 'listened',
        },
      );
      final meta = resolveListeningWorkMeta(
        ListeningHistoryEntry(workKey: 'rj:RJ999001', track: track),
        byListeningKey: const {},
        byRjCode: const {},
      );
      expect(meta.voiceActors, ['CV Hana']);
      expect(meta.circleName, 'Night Circle');
      expect(meta.tags, containsAll(['Ear', 'Whisper']));
      expect(meta.completed, isTrue);
    });
  });

  group('SqliteListeningActivityDetailsRepository.loadWorkDurationsInRange', () {
    late Database db;
    late AppDatabase appDb;
    late SqliteListeningActivityDetailsRepository detailsRepo;

    setUp(() async {
      db = await SqliteDatabase.open(inMemoryDatabasePath);
      await AppDatabase.createSchemaForTest(db);
      appDb = AppDatabase.test(db);
      detailsRepo = SqliteListeningActivityDetailsRepository(appDb);
    });

    tearDown(() => db.close());

    test('sums work durations within half-open date bounds', () async {
      final work1 = _track('RJ111111', 'First Work');
      final work2 = _track('RJ222222', 'Second Work');
      await appDb.importListeningBatch('batch-1', [
        ListeningDayRecord(
          date: '2026-06-01',
          totalMs: 60000,
          works: [
            ListeningWorkRecord(
              workKey: 'rj:RJ111111',
              track: work1,
              milliseconds: 60000,
              lastPlayedAtMs: 1000,
            ),
          ],
        ),
        ListeningDayRecord(
          date: '2026-06-10',
          totalMs: 120000,
          works: [
            ListeningWorkRecord(
              workKey: 'rj:RJ111111',
              track: work1,
              milliseconds: 90000,
              lastPlayedAtMs: 2000,
            ),
            ListeningWorkRecord(
              workKey: 'rj:RJ222222',
              track: work2,
              milliseconds: 30000,
              lastPlayedAtMs: 2500,
            ),
          ],
        ),
        ListeningDayRecord(
          date: '2026-06-15',
          totalMs: 180000,
          works: [
            ListeningWorkRecord(
              workKey: 'rj:RJ222222',
              track: work2,
              milliseconds: 180000,
              lastPlayedAtMs: 3000,
            ),
          ],
        ),
      ]);

      final june10To15 = await detailsRepo.loadWorkDurationsInRange(
        start: DateTime(2026, 6, 10),
        endExclusive: DateTime(2026, 6, 16),
      );
      expect(june10To15.length, 2);
      expect(june10To15[0].entry.workKey, 'rj:RJ222222');
      expect(june10To15[0].duration, const Duration(milliseconds: 210000));
      expect(june10To15[1].entry.workKey, 'rj:RJ111111');
      expect(june10To15[1].duration, const Duration(milliseconds: 90000));

      final allTime = await detailsRepo.loadWorkDurationsInRange();
      expect(allTime.length, 2);
      expect(allTime[0].entry.workKey, 'rj:RJ222222');
      expect(allTime[0].duration, const Duration(milliseconds: 210000));
      expect(allTime[1].entry.workKey, 'rj:RJ111111');
      expect(allTime[1].duration, const Duration(milliseconds: 150000));

      // Removing a history entry preserves its aggregated listening duration.
      await appDb.removeListeningHistoryEntries({'rj:RJ111111'});
      final afterDelete = await detailsRepo.loadWorkDurationsInRange();
      expect(afterDelete.length, 2);
      expect(afterDelete[1].entry.workKey, 'rj:RJ111111');
      expect(afterDelete[1].entry.track.groupTitle, 'RJ111111');
      expect(afterDelete[1].duration, const Duration(milliseconds: 150000));
    });
  });
}
